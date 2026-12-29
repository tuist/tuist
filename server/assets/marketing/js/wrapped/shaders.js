/*
 * Tuist Wrapped: the GLSL that says what the cloud does, apart from how the
 * renderer draws it (see world-gl.js).
 *
 * - REST_GLSL says where a particle rests, from the two formations around
 *   the scroll position, and where the solid surface under them is. It
 *   opens with the wall of a funnel, the one shape the shaders work out
 *   themselves: a funnel's particles run along its wall, and its waves
 *   stand in the lamp's light.
 * - FLOW_GLSL is one step of the flow field that carries particles off
 *   their resting place.
 * - LAMP_GLSL lights a particle from the world's lamp and from its rays,
 *   a second light that comes in shafts, and BEAM_FS draws those shafts
 *   in the air.
 * - GRAIN_GLSL draws it as a solid grain, sharp or out of focus.
 * - SURFACE_GLSL and SURFACE_FS are the water under a funnel's particles,
 *   and the fine dust on it.
 * - BLUR_FS and GLOW_FS are the glow of the lit cloud: the light its grains
 *   scatter into the air around them.
 *
 * The flow field follows the GPGPU particles of
 * https://github.com/cullenwebber/three-ml-sharp: a noise field picks up
 * patches of the cloud and carries them along. Here a particle then comes
 * back to its resting place, where the demo's fade out and start again.
 */

import { SIMPLEX_4D } from "./noise.js";

const LOGO_COUNT = 6;

const HASH = `
float hash(uint x) {
  x = x * 747796405u + 2891336453u;
  x = ((x >> ((x >> 28u) + 4u)) ^ x) * 277803737u;
  return float((x >> 22u) ^ x) / 4294967296.0;
}`;

// The wall of the funnel among the two formations on screen (see the
// maelstrom in scenes.js). Two funnels cannot be neighbours: there is one
// set of these.
const WALL = `
const float TAU = 6.28318530718;

// The funnel's radius at its mouth and at its eye, how the one tapers into
// the other, and how many turns it twists over its length.
uniform vec4 u_wall;
// Its swell: the main wave's height as a share of the radius, its crests
// around and along the funnel, and where it sits (radians).
uniform vec4 u_swell;
// How sharp the swell's crests are, how far the funnel's axis meanders
// (world units), and, as shares of the radius, how far the foam's waves
// lift the surface and how far behind the particles the solid water lies.
uniform vec4 u_crest;
// The four smaller waves across the swell, one a column: crests around and
// along, height, phase.
uniform mat4 u_chop;
// How far the funnel is turned about its axis, in radians.
uniform float u_roll;
// The ridges: the waves between the swell and the foam in size, as a
// picture of the wall unrolled (see maelstromRelief in scenes.js). A texel
// holds the height, from -1 to 1, and its slope around the funnel and down
// it, a radian.
uniform sampler2D u_relief;
// Their height as a share of the radius, and how far they gather the
// particles toward their crests, around the funnel (radians) and along it
// (lengths), for a slope of one.
uniform vec3 u_ridge;

vec2 turn(vec2 v, float angle) {
  float c = cos(angle);
  float s = sin(angle);
  return vec2(c * v.x - s * v.y, s * v.x + c * v.y);
}

// The funnel's radius at a place along it, from the mouth (0) to the eye (1).
float bore(float along) {
  return mix(u_wall.x, u_wall.y, pow(clamp(along, 0.0, 1.0), u_wall.z));
}

// Where its axis is there.
vec2 axisAt(float along) {
  float t = along * TAU;
  return u_crest.y * vec2(sin(t * 0.9 + 0.4), cos(t * 0.7 + 1.1));
}

// The swell at a point of the wall, given in radians around the funnel and
// along it: how far the wall moves in, as a share of the radius (x); the
// main wave's height, from -1 to 1 (y); and the swell's slope around the
// funnel and down it (z, w). ridge is how high up a ridge the point is,
// from -1 in a hollow to 1 on a crest.
vec4 swellAt(float u, float sigma, out float ridge) {
  // The main wave has a sharper crest than trough.
  float phase = u_swell.y * u + u_swell.z * sigma + u_swell.w;
  float h = sin(phase * 0.5);
  float steep = pow(max(abs(h), 1e-4), u_crest.x - 1.0);
  float crest = 1.0 - 2.0 * steep * abs(h);
  float slope = -u_crest.x * steep * sign(h) * cos(phase * 0.5);
  vec4 swell = vec4(u_swell.x * crest, crest, u_swell.x * slope * u_swell.yz);
  for (int j = 0; j < 4; j++) {
    vec4 w = u_chop[j];
    float at = w.x * u + w.y * sigma + w.w;
    swell.x += w.z * sin(at);
    swell.zw += w.z * w.xy * cos(at);
  }
  vec3 relief = textureLod(u_relief, vec2(u, sigma) / TAU, 0.0).xyz;
  ridge = relief.x;
  swell.x += u_ridge.x * relief.x;
  swell.zw += u_ridge.x * relief.yz;
  return swell;
}

vec4 swellAt(float u, float sigma) {
  float ridge;
  return swellAt(u, sigma, ridge);
}

// How much room a point of the funnel's own space has to its wall, as a
// share of the radius there: 1 on the axis, 0 on the wall, less outside
// it. The funnel is given by where its mouth is on z and by its length;
// in front of the mouth there is no wall, and past the eye there is no room.
float room(vec3 q, vec2 funnel) {
  if (funnel.y <= 0.0) return 1.0;
  float along = (funnel.x - q.z) / funnel.y;
  if (along <= 0.0) return 1.0;
  if (along >= 1.0) return -1.0;
  float sigma = along * TAU;
  vec2 d = turn(q.xy, -u_roll) - axisAt(along);
  float u = atan(d.y, d.x) - u_wall.w * sigma;
  return 1.0 - length(d) / (bore(along) * (1.0 - swellAt(u, sigma).x));
}
`;

export const REST_GLSL = `
precision highp sampler2D;
${WALL}
uniform mat4 u_viewProj;
uniform vec2 u_pointer;
uniform float u_pointerRadius;
uniform float u_aspect;
// Per formation: its position, its stretch, and its turn about the axis. A
// funnel does not turn; its particles circle it instead (see u_stream).
uniform vec3 u_posA;
uniform vec3 u_posB;
uniform vec3 u_scaleA;
uniform vec3 u_scaleB;
uniform vec2 u_spin;
// A formation laid out ahead of time may have a pulse, a wave that runs
// out through it from its axis: how far it lifts the formation toward the
// viewer (the formation's own units), its crests along a unit of radius
// (radians), its arms around the axis (0 makes rings of it, more a
// spiral), and how far it has run (radians).
uniform vec4 u_pulseA;
uniform vec4 u_pulseB;
// The camera's station, and how far from it such a formation is lit: all
// of it within the first distance, none of it beyond the second. What lies
// at the end of the way there stays in the dark until the camera is near.
uniform vec3 u_station;
uniform vec2 u_duskA;
uniform vec2 u_duskB;
// How far through a morph the dark end of a funnel holds on before it
// leaves for the next formation (0 to 1).
uniform float u_hold;
// A funnel: where its mouth is on its own z axis, and its length, which is
// zero for a formation that is not one.
uniform vec2 u_funnelA;
uniform vec2 u_funnelB;
// Where along a funnel the light dies (from, to), and the exposure.
uniform vec3 u_lightA;
uniform vec3 u_lightB;
// The funnel's foam, over its wall unrolled (see maelstromWall in
// scenes.js): how far a particle that starts there is pushed around the
// wall and along it, in turns and in lengths; how far the surface is
// lifted, from -1 to 1; and how bright the foam is.
uniform sampler2D u_foam;
// The funnel's particles run down it and circle it: how far they have run,
// in lengths of it, and how far they have circled, in radians.
uniform vec2 u_stream;
// Its purple streak, a ribbon of purple water that the stream carries down
// the funnel: half its width, in radians around the funnel; where around
// the funnel it runs; and how far into the funnel it has grown from the
// mouth (0 not at all, above 1 all the way). It gives off a little light
// of its own (u_streakLight), so it is one unbroken ribbon where the lamp
// does not reach.
uniform vec3 u_streak;
uniform float u_streakLight;
// Its spray: the share of the particles a crest throws off, and how far,
// in world units.
uniform vec2 u_spray;
// How much of the light the water down in a trough loses (0 none, 1 all).
uniform float u_hollow;
// The ridges' own light and dark: how much of the light the water in the
// hollow between two ridges loses, and how much brighter the water on a
// ridge's crest is.
uniform vec2 u_ridgeLook;
// The morph from A to B: progress, how spread out the departures are, how
// long the shortest and the longest flight take (all as shares of the
// morph), how much the points tumble on the way, and which way they circle
// the axis.
uniform float u_morph;
uniform float u_stagger;
uniform vec2 u_flight;
// The camera's way from A's stop to B's, along z: the z a particle may
// stand at when the morph starts without having to leave at once, and the
// morph per world unit the camera travels (zero when it does not advance).
uniform vec2 u_lead;
uniform float u_turbulence;
uniform float u_swirl;
// 1 when formation B does not whirl in: A parts down its middle into it.
// 2 when every particle flies straight to its place in B.
// 3 when A, a ball, is unrolled flat and B is made of the ground it
// becomes (see u_ground, and the blinds in scenes.js).
uniform float u_part;
// Formation A, a ball, is unrolled about one place on it into the ground
// B lies on: the way up at that place, and the ball's radius, in world
// units. The ball lets go of its roundness over the part of the morph
// from u_unroll.x to u_unroll.y: a dot stays as far from that place over
// the ground as it was over the ball, so the horizon rises and
// straightens and nothing is torn. A dot whose place in B is no further
// from where it is on the ground than u_gather.w goes there, in B's
// order: it starts between u_gather.x and u_gather.y of the morph and
// takes u_gather.z of it. So the ground under B becomes B. Any other dot
// goes dark where it is, over the part from u_unroll.z to u_unroll.w, and
// comes up in its place in B in the same order: nothing crosses the
// picture.
uniform vec4 u_ground;
uniform vec4 u_unroll;
uniform vec4 u_gather;
// Formation A, one of straight lines (see u_ruleA), is drawn into B, a
// ball: how far its grains have run in along their lines for it, toward
// its middle, over how much of the last of that way they are drawn onto
// the ball (zero when A is not drawn into B), and how far along A's axis
// from its middle they land on the ball, from the nearest to the furthest
// of them. And how far the grains run while the one with the furthest to
// go over the ball glides to its place. All in A's own measures along
// its axis.
uniform vec4 u_pour;
uniform float u_glide;
// A formation with bars on a ball (see the globe in scenes.js): the ball's
// radius, in the formation's own measures, which is zero for a formation
// that has none, and how far its bars have risen, from 0 to 1. Of A, and
// of B.
uniform vec4 u_rise;
// Formation A, a room the camera stands in, is wrung into B, a formation
// of straight lines (see u_ruleB): where along the world's z the far end
// of the room is, how long the room is (zero when it is not wrung), how
// far its walls are from the axis, and how far round the axis its far end
// is turned, in radians, which grows while it winds on. And of B: how
// wide its waist is and how far out
// its ends are, in world units, and the share of the room's length, from
// its far end, that is turned at all.
uniform vec4 u_wring;
uniform vec3 u_wringB;
// A formation of straight lines (see the hourglass in scenes.js): the axis
// its grains run along, in its own measures, and half its length, which is
// zero for a formation that is not one. And how far its grains have run.
uniform vec4 u_ruleA;
uniform vec4 u_ruleB;
uniform float u_ran;
// Its sheet hides what is behind it: the share of its light a grain keeps
// on the side of the formation that faces away from the camera.
uniform float u_far;
// And the sheet is wrung about the axis: how far round it a grain at
// either end of the formation is turned, in radians, the two ends
// opposite ways. So a line of it is an S through the waist, not straight.
uniform float u_wrung;
// Its purple is a stream of grains that runs down it with the rest: where
// round the waist the lines it runs on cross it, in radians, half its
// width, in radians too, how far to either side it sways on its way down,
// in radians, and how far the grains have run since the moment a page
// without motion shows. Only a grain whose tint says so (see the
// hourglass in scenes.js) takes its colour.
uniform vec4 u_stripe;
// Blinds (see the blinds in scenes.js): whether A is a formation of them,
// and whether B is. Their lines are parted in the middle (u_gap): half
// the opening's width and half its height, in world units, how round it
// is (the higher, the longer and finer its two ends), and how many times
// brighter the lines are where they lie closest, along its two edges.
// And the lines along its edges sway (u_ripple): how far, in world
// units, how fast the sway turns along a line, in radians a world unit,
// where in its turn it is, in radians, and the share of it a line far
// from the opening has.
// The lines lie as their place says: the ways across them, up the
// picture and out of it toward the camera, in the world.
uniform vec4 u_slats; // z: height in view, w: full height of the blinds
// How far the blinds have gathered, the bottom line and peak height in
// screen heights, and the share of the grains left lit on each trace.
uniform vec4 u_signal;
// Progress from the traces, flow time, visible share and slat width.
uniform vec4 u_sand;
// Sand to Xcode, Xcode to all marks, and the share of grains in the marks.
uniform vec3 u_systems;
uniform highp sampler2D u_logos;
uniform vec3 u_logoBoxes[${LOGO_COUNT}];
uniform vec4 u_gap;
uniform vec4 u_ripple;
uniform vec3 u_layX;
uniform vec3 u_layY;
uniform vec3 u_layZ;
uniform vec3 u_viewer;
uniform float u_time;
uniform float u_wave;
// The title of formation A, which its lip is thrown across: the title's
// centre, and its half width and half height in world units.
uniform vec3 u_lipAt;
uniform vec2 u_lipHalf;

${HASH}

// A few slow waves through space.
vec3 drift(vec3 p, float t) {
  return vec3(
    sin(p.y * 1.7 + p.z * 0.9 + t * 0.9) + 0.5 * sin(p.z * 2.3 - p.x * 1.1 + t * 1.3),
    sin(p.z * 1.3 + p.x * 1.5 + t * 0.7 + 1.7) + 0.5 * sin(p.x * 2.9 + p.y * 0.8 - t * 1.1),
    sin(p.x * 1.1 + p.y * 1.9 + t * 0.8 + 3.1));
}

// A particle of a formation's lip (see the maelstrom in scenes.js): it
// is not part of the funnel's wall, and stands where the title is, in
// the title's own measure. A ripple runs along it, faster while the page
// scrolls.
const float LIP_TAG = 3.0;

vec3 lipPoint(vec3 p) {
  float ripple = 0.1 * sin(p.x * 5.0 - u_time * 4.0);
  return u_lipAt + vec3(p.x * u_lipHalf.x, (p.y + ripple) * u_lipHalf.y, p.z);
}

// A particle's place in one formation: where it is, the way the surface
// under it faces (not normalised), its look (shade, tint, order and drift,
// see scenes.js), how much light reaches it, when it is due to leave for
// the next formation, from 0 to 1 (below 0, the next formation says), and
// how much of it is to be seen at all (see onWall).
struct Spot {
  vec3 world;
  vec3 facet;
  vec4 look;
  float lit;
  float due;
  float seam;
};

// A particle of a formation laid out ahead of time. Its three more numbers
// are the way its surface faces. The formation's pulse lifts it and tilts
// the surface under it, so the lamp shows the wave pass.
Spot placed(vec3 p, vec4 look, vec3 facet, float spin, vec3 scale, vec3 pos, vec4 pulse, vec2 dusk) {
  float r = max(length(p.xy), 1e-3);
  float phase = pulse.y * r + pulse.z * atan(p.y, p.x) - pulse.w;
  p.z += pulse.x * sin(phase);
  facet.xy -= facet.z * pulse.x * cos(phase) * (pulse.y * p.xy / r + pulse.z * vec2(-p.y, p.x) / (r * r));
  vec3 world = pos + vec3(turn(p.xy, spin), p.z) * scale;
  float lit = 1.0 - smoothstep(dusk.x, dusk.y, distance(world, u_station));
  return Spot(world, vec3(turn(facet.xy, spin), facet.z) / scale, look, lit, -1.0, 1.0);
}

// How purple the water is at a place on a funnel's wall, given in radians
// around it and along it: 1 inside the streak, which runs down the funnel
// at one place around it, with the stream, so the water that is purple
// stays purple all the way into the eye.
float streakAt(float u, float along) {
  float aside = abs(mod(u - u_streak.y + 3.14159265, TAU) - 3.14159265);
  return (1.0 - smoothstep(0.5 * u_streak.x, u_streak.x, aside)) * (1.0 - smoothstep(u_streak.z - 0.2, u_streak.z, along));
}

// A particle on a funnel's wall. p is where it started out (radians around
// the funnel, lengths along it) and its height off the surface in world
// units; its three more numbers are its dice (see the maelstrom in
// scenes.js). It runs down the wall and around it through waves that stay
// where they are: the foam pushes it aside and lights it up as it crosses a
// line of it, the ridges gather it toward their crests, so a crest is a
// dense line of grains and the hollow behind it is thin, it rides over the
// swell, and a crest may throw it off. It
// runs down the lit part of the funnel and starts over at the mouth where
// the light is dead. It is unseen around that moment (its seam) wherever
// it is: in a morph it is off to the next formation in one place and not
// yet in the other, and would jump. A particle that started out past the
// light stays there, in the dark: those are the ones the next formation
// takes first.
Spot onWall(vec3 p, vec4 look, vec3 dice, vec3 scale, vec3 pos, vec2 funnel, vec3 light) {
  // Every particle keeps a pace of its own, so they overtake one another.
  float pace = 0.75 + 0.5 * dice.z;
  float run = max(light.y, 0.05);
  bool runs = p.y < run;
  float place = runs ? mod(p.y + u_stream.x * pace, run) : p.y;
  vec2 start = vec2((p.x + u_stream.y * pace) / TAU, place);
  vec4 foam = textureLod(u_foam, start, 0.0);
  float u = (start.x + foam.x) * TAU;
  float along = place + foam.y;
  vec2 uphill = textureLod(u_relief, vec2(u / TAU, along), 0.0).yz;
  u += u_ridge.y * uphill.x;
  along += u_ridge.z * uphill.y;
  float sigma = along * TAU;
  float ridge;
  vec4 swell = swellAt(u, sigma, ridge);

  // The higher the crest it is on, the more dice throw their particle off.
  float throwing = u_spray.x * (0.3 + 0.7 * clamp(swell.y, 0.0, 1.0));
  float thrown = clamp((throwing - dice.x) / max(0.25 * u_spray.x, 1e-5), 0.0, 1.0);
  float base = bore(along);
  float share = 1.0 - swell.x - u_crest.z * foam.z;
  float radius = base * share + p.z - thrown * dice.y * u_spray.y;
  float theta = u + u_wall.w * sigma;
  vec2 radial = vec2(cos(theta), sin(theta));
  vec3 q = vec3(turn(axisAt(along) + radial * radius, u_roll), funnel.x - along * funnel.y);

  // The wall is the surface r = R(theta, z), and its normal into the funnel
  // is (-1, dR/dtheta / R, dR/dz) along the radius, the tangent around the
  // funnel and z. The swell shapes it; the foam's waves are too fine to.
  float taper = (u_wall.y - u_wall.x) * u_wall.z * pow(max(along, 0.01), u_wall.z - 1.0) / TAU;
  float around = -base * swell.z;
  float down = taper * share - base * swell.w;
  float tangent = around / (base * max(share, 0.05));
  vec3 facet = vec3(
    turn(vec2(-radial.y, radial.x) * tangent - radial, u_roll),
    (TAU / funnel.y) * (u_wall.w * around - down));

  // Its shade is the water's own, and the foam's where it crosses foam.
  look.x = mix(clamp(look.x + (1.0 - look.x) * foam.w, 0.0, 1.0), 0.7 + 0.3 * fract(dice.x * 913.0), thrown);
  look.y = streakAt(u, along);
  look.w += thrown;
  // A trough lies in the hollow between two crests, which keep the light
  // off it: the lower the water, the darker.
  float height = clamp(0.5 + 0.5 * swell.x / max(u_swell.x, 1e-3), 0.0, 1.0);
  look.x *= mix(1.0 - u_hollow * (1.0 - thrown), 1.0, smoothstep(0.0, 1.0, height));
  // So does a ridge to the hollow behind it, and its own crest is foam.
  look.x *= mix(1.0 - u_ridgeLook.x * (1.0 - thrown), 1.0, smoothstep(-0.7, 0.5, ridge));
  look.x = min(1.0, look.x * (1.0 + u_ridgeLook.y * smoothstep(0.35, 0.95, ridge)));
  float lit = smoothstep(0.0, 0.04, along) * (1.0 - smoothstep(light.x, light.y, along));
  // A funnel empties from its mouth inward, behind the camera that moves
  // into it: the deeper a particle is, the later it is due.
  float due = runs ? 1.0 - run + place : -1.0;
  float seam = runs ? smoothstep(0.0, 0.03, place) * (1.0 - smoothstep(run - 0.05, run, place)) : 1.0;
  return Spot(pos + q * scale, facet / scale, look, lit, due, seam);
}

// v turned about the axis k, a unit vector, by an angle in radians.
vec3 about(vec3 v, vec3 k, float angle) {
  return v * cos(angle) + cross(k, v) * sin(angle) + k * dot(k, v) * (1.0 - cos(angle));
}

// A grain of a formation of straight lines (see the hourglass in
// scenes.js). p is where it started out on its line, and its three more
// numbers are the way the line runs, for one unit along the formation's
// axis. It runs along its line at a pace of its own, from one end of the
// formation to the other, and starts over there: it is unseen around that
// moment (its seam), like a funnel's. The surface under it is the sheet
// its line lies in, which faces away from the axis. Where that is away
// from the camera too, the grain is on the far side of the formation,
// behind the sheet, and all but dark (u_far): seen through the near side
// its lines would lean the other way, and the twist would read as a cross.
//
// How far along the axis from the formation's middle the grain is now.
float ruledAlong(vec3 p, vec4 rule, uint id) {
  float pace = 0.6 + 0.8 * hash(id + 31u);
  return mod(dot(p, rule.xyz) + rule.w + u_ran * pace, 2.0 * rule.w) - rule.w;
}

// Where on its line the grain is when it is that far along the axis, in
// the formation's own measures.
vec3 ruledPoint(vec3 p, vec3 run, vec4 rule, float along) {
  p += run * (along - dot(p, rule.xyz));
  // Wrung: turned about the axis, the further from the waist the more.
  return about(p, rule.xyz, u_wrung * along / rule.w);
}

// The grain there. The last number but one is how far along the axis the
// flow alone has brought it, which is where it is unless something else has moved it
// along its line besides.
Spot ruledAt(vec3 p, vec4 look, vec3 run, vec3 scale, vec3 pos, vec4 rule, vec2 dusk, float along, float ridden, uint id) {
  vec3 out_ = p + run * (along - dot(p, rule.xyz)) - rule.xyz * along;
  vec3 facet = cross(cross(rule.xyz, out_), run) + 1e-5 * run;
  facet = about(facet, rule.xyz, u_wrung * along / rule.w);
  p = ruledPoint(p, run, rule, along);
  vec3 world = pos + p * scale;
  float lit = 1.0 - smoothstep(dusk.x, dusk.y, distance(world, u_station));
  float toward = dot(normalize(facet / scale), normalize(u_viewer - world));
  lit *= mix(u_far, 1.0, smoothstep(-0.25, 0.15, toward));
  float seam = smoothstep(0.0, 0.12, 1.0 - abs(along) / rule.w);
  // It fills from its waist out to its ends, by where its grains are now.
  look.z = clamp(0.85 * abs(along) / rule.w + 0.15 * look.z, 0.0, 1.0);
  // The purple stream. It lies along the sheet's own lines, like dye in
  // the flow, and rides down them with the grains: what is purple is told
  // by where a grain would be had the flow stood still (u_stripe.w), so a
  // purple grain stays purple while it runs, and the stream's sway and its
  // thick and thin places run down the sheet with it, through the waist
  // and round with the lines. A grain keeps a pace of its own, so over
  // many seconds it falls behind the place it was in or gets ahead of it,
  // and may leave the stream or join it. The stream's edge is not a line:
  // fewer and fewer of the grains are purple toward it.
  vec3 waist = out_ - run * along + rule.xyz * along;
  float round_ = atan(waist.z, dot(waist, cross(rule.xyz, vec3(0.0, 0.0, 1.0))));
  float rode = ridden - u_stripe.w;
  float sway = u_stripe.z * sin(1.7 * rode + 0.7 * sin(0.9 * rode));
  float wide = u_stripe.y * (0.85 + 0.35 * sin(3.3 * rode + 1.7));
  float off = abs(mod(round_ - u_stripe.x - sway + 3.14159265, TAU) - 3.14159265);
  look.y *= step(hash(id + 77u), 1.0 - smoothstep(0.6 * wide, 1.15 * wide, off));
  return Spot(world, facet / scale, look, lit, -1.0, seam);
}

Spot ruled(vec3 p, vec4 look, vec3 run, vec3 scale, vec3 pos, vec4 rule, vec2 dusk, uint id) {
  float along = ruledAlong(p, rule, id);
  return ruledAt(p, look, run, scale, pos, rule, dusk, along, along, id);
}

// The bottom three traces stay flat. The ten behind them crest at
// different positions, with wider, shallower peaks toward the front.
float signalPeak(float x, float trace) {
  if (trace < 3.0) return 0.0;
  float level = (trace - 2.0) / 10.0;
  float center = 0.08 * cos(TAU * level) + 0.014 * sin(u_time * 2.0 + level * 3.0);
  float d = (x - center) / mix(0.17, 0.085, level);
  return level * exp(-d * d * (0.8 + 0.2 * d * d));
}

// Group by the original slat height so a row stays together while the
// opening closes. Relight the spare grains to fill gaps left by the map.
void signalLine(inout vec3 own, inout vec4 look, inout float lit, float trace, vec3 jitter) {
  float gather = smoothstep(0.22, 0.72, u_signal.x);
  float rank = fract(jitter.z * 37.0);
  lit = mix(lit, step(rank, u_signal.w), gather);
  if (lit <= 0.0 && rank > u_sand.z) return;

  const float pitch = 0.011;
  float x = own.x / (u_slats.z * u_aspect);
  float rise = smoothstep(0.72, 0.94, u_signal.x);
  float peak = rise * signalPeak(x, trace);
  float height = pitch * trace + u_signal.z * peak;
  // A nearer crest hides the line behind it instead of crossing it.
  if (rise > 0.0 && abs(x) < 0.35) {
    float front = 0.0;
    for (float i = 3.0; i < trace; i += 1.0) {
      front = max(front, pitch * i + u_signal.z * rise * signalPeak(x, i));
    }
    if (trace > 3.0) lit *= smoothstep(0.0, 0.005, height - front);
  }
  float y = 0.5 - u_signal.y + height + (jitter.y + jitter.z) * 0.0015;
  own.y = mix(own.y, y * u_slats.z, gather);
  look.x = mix(look.x, 0.32 + 0.27 * jitter.x, gather);
  look.y = mix(look.y, smoothstep(0.12, 0.8, peak), gather);
}

// The crest builds up slowly and spills down the slope. Both the resting
// sand and the grains landing on it follow this same surface.
float heapHeight(float radius, float angle) {
  float phase = fract(0.21 * u_sand.y - 2.6 * radius + 0.09 * sin(3.0 * angle) * smoothstep(0.0, 0.07, radius));
  float crest = smoothstep(0.0, 0.76, phase) - smoothstep(0.76, 1.0, phase);
  return -0.133 - 0.62 * radius + 0.016 * crest * exp(-10.0 * radius);
}

// Curl each trace around the axis, keeping its left and right halves on
// their own sides. The nearest grains pinch together to feed the stream.
void hourglassSand(inout vec3 own, inout vec4 look, inout float lit, float row, vec3 jitter, bool behindText) {
  bool upper = row >= 6.0;
  float band = (upper ? row - 6.0 : 5.0 - row) + jitter.x + 0.5;
  float level = band / (upper ? 7.0 : 6.0);
  float visible = step(fract(jitter.z * 37.0), u_sand.z);
  if (lit <= 0.0 && visible == 0.0) return;

  const float neck = 0.095;
  const float fallTime = 0.75;
  const float slideTime = 2.7;
  float seed = jitter.y + 0.5;
  float depth = fract(seed * 31.0);
  float t = 0.0;
  if (upper) {
    // The core drains faster than the lanes rubbing against the wall.
    // Time zero is the instant this grain leaves the neck.
    float feed = mix(15.0, 46.0, depth);
    float cycle = feed + fallTime + slideTime;
    t = fract(1.0 - level + u_sand.y / cycle) * cycle - feed;
    level = max(0.0, -t / feed);
  } else {
    // Move equal areas of sand out from the impact. As the circumference
    // grows the grains slow down, with the buried layers moving least.
    level = fract(level + u_sand.y * mix(0.024, 0.003, depth));
  }
  float form = smoothstep(0.08 + 0.14 * (1.0 - level), 0.72 + 0.23 * level, u_sand.x);
  lit = mix(lit, visible, form);
  if (lit <= 0.0) return;

  float angle = TAU * own.x / u_sand.w;
  vec2 side = vec2(sin(angle), cos(angle));
  float pinch = smoothstep(0.04 + 0.12 * level, 0.6 + 0.32 * level, u_sand.x);
  float radius, y, light;
  float glint = fract(seed * 17.0);
  float violet = step(0.96 - 0.82 * step(0.78, seed) * abs(side.x), fract(seed * 71.0));
  if (upper && t >= 0.0) {
    float fall = min(t / fallTime, 1.0);
    float slide = max((t - fallTime) / slideTime, 0.0);
    // Gather the middle of the falling stream before its ends, so the
    // traces don't leave a rectangular curtain between the two slopes.
    pinch = mix(pinch, 1.0, smoothstep(0.3, 0.55, u_sand.x) * 4.0 * fall * (1.0 - fall));
    radius = (0.004 + 0.003 * fall) * sqrt(depth) + 0.32 * slide;
    y = mix(neck, heapHeight(radius, angle), fall * (0.35 + 0.65 * fall));
    light = 0.1 + 0.28 * glint;
    float fade = 1.0 - smoothstep(0.7, 1.0, slide);
    if (behindText) fade *= mix(0.16, 1.0, smoothstep(0.04, 0.098, abs(y)));
    lit *= mix(1.0, fade, form);
  } else {
    // Equal intervals of time occupy less height in the wider part of
    // the bowl. The lanes converge and accelerate as the opening narrows.
    float r = upper ? pow(level, 0.44) : sqrt(level);
    float ridge = sin(13.0 * angle + 3.0 * r) * sin(7.0 * angle - r);
    radius = 0.32 * r * (1.0 + 0.065 * ridge);
    if (upper) {
      radius = sqrt(depth) * (0.004 + radius * (1.0 - exp(-7.5 * r * r)));
      y = neck + 0.3 * pow(r, 1.5);
    } else {
      y = heapHeight(radius, angle) - 0.006 * depth;
    }
    light = (0.08 + 0.65 * glint * glint) * (0.74 + 0.44 * ridge + 0.32 * side.x);
    if (!upper) light *= 1.4;
  }
  float width = mix(0.64, 1.0, smoothstep(0.5, 1.0, u_aspect));
  vec3 grain = vec3(radius * side.x * width, y, radius * side.y * 0.36);
  // Draw the traces up from their baseline so the push in doesn't take
  // them below the frame. The neck gathers first, then the outer slopes.
  own.y += (u_signal.y - 0.5) * u_slats.z * u_sand.x;
  own = mix(own, grain * u_slats.z, vec3(pinch, form, form));
  look.xy = mix(look.xy, vec2(light, violet), form);
}

int logoGroup(vec3 jitter) {
  return int(fract(jitter.y * 53.0) * float(u_logoBoxes.length()));
}

vec4 logoSample(int group, float rank) {
  int id = min(16383, int(rank * 16384.0));
  return texelFetch(u_logos, ivec2(id % 256, id / 256 + 64 * group), 0);
}

// The same grains that fall through the neck fill the hammer and its
// blueprint. Each group then follows its own arc to a caption.
void buildSystems(inout vec3 own, inout vec4 look, inout float lit, vec3 jitter) {
  float rank = fract(jitter.z * 37.0);
  float start = 0.48 * (jitter.y + 0.5);
  float gather = smoothstep(start, start + 0.52, u_systems.x);
  float density = u_systems.z * mix(0.55, 1.0, smoothstep(0.5, 1.3, u_aspect));
  lit = mix(lit, step(rank, density), gather);
  if (lit <= 0.0) return;

  int group = logoGroup(jitter);
  vec4 first = logoSample(0, jitter.x + 0.5);
  vec4 last = logoSample(group, jitter.x + 0.5);
  float delay = 0.1 * first.y + 0.08 * (jitter.z + 0.5);
  float split = smoothstep(delay, delay + 0.82, u_systems.y);
  vec3 box = u_logoBoxes[group];
  float size = min(0.485, 0.78 * u_aspect);
  // Pull the groups apart ahead of the change in silhouette, so
  // their outlines stay readable as they pass through the middle.
  float travel = split * (2.0 - split);
  vec2 at = mix(vec2(0.0, -0.115), box.xy, travel);
  float arc = 4.0 * split * (1.0 - split);
  at.y += arc * (0.06 * cos(float(group) * 3.14159) + 0.025 * jitter.y);
  vec4 mark = mix(first, last, smoothstep(0.18, 0.86, split));
  vec2 shimmer = 0.008 * jitter.yz + 0.003 * sin(3.0 * u_time + 32.0 * jitter.zy);
  float depth = mark.w * fract(jitter.z * 19.0);
  vec3 relief = vec3(mark.xy - 0.5 + shimmer, 0.14 * (0.5 - depth));
  relief.xz = turn(relief.xz, 0.29 + 0.07 * sin(u_time * 2.0));
  relief.yz = turn(relief.yz, -0.19);
  relief *= mix(size, box.z, travel) * (1.0 - 0.33 * arc);
  // Tilt around each mark's own centre, even at the edges of a wide view.
  at *= 1.0 - relief.z * u_slats.z / distance(u_station, u_posA);
  // Draw the bowls through the throat before fanning the grains back out.
  own = mix(own, (vec3(at, 0.0) + relief) * u_slats.z, gather);
  own.x *= 1.0 - 3.5 * gather * (1.0 - gather);

  float gleam = fract(17.0 * jitter.y);
  float face = 1.0 + 0.5 * (mark.y - mark.x);
  float shade = mark.z * (0.14 + 0.7 * gleam * gleam) * mix(face, 0.36 - 0.26 * depth, mark.w);
  // Keep the hourglass's violet flecks on the same grains as the marks split.
  float violet = step(0.85, fract((jitter.y + 0.5) * 71.0));
  look.xy = mix(look.xy, vec2(shade, violet), gather);
}

// A grain of blinds (see the blinds in scenes.js). It is on its line
// where the line lies shut, with the line's own number where a point has
// its height, and its three more numbers are how far off the middle of
// its line it is, whether it stays lit, and its depth off the plane.
// The opening is widest in the middle of the picture and closes to a
// point at either end. A line above the middle is moved up out of it and
// one below the middle down, the less the further off it is, so none is
// lost and none crosses another: the lines that lay where the opening is
// lie close together along its edges, which are the brighter for it, and
// those far from it hardly move.
Spot slatted(vec3 p, vec4 look, vec3 more, vec3 scale, vec3 pos, vec2 dusk, vec3 jitter) {
  vec2 at = p.xy * scale.xy;
  float along = at.x / u_gap.x;
  float open = 1.0 - smoothstep(0.1, 0.38, u_signal.x);
  float edge = open * u_gap.y * pow(max(0.0, 1.0 - along * along), u_gap.z);
  float side = at.y < 0.0 ? -1.0 : 1.0;
  float out_ = sqrt(at.y * at.y + edge * edge);
  float tight = 1.0 - abs(at.y) / max(out_, 1e-5);
  float sway = u_ripple.x * mix(u_ripple.w, 1.0, tight) * sin(u_ripple.y * at.x - u_ripple.z + 1.3 * side + 6.2832 * p.z * u_ripple.w);
  at.y = side * out_ + open * sway;
  look.x *= 1.0 + (u_gap.w - 1.0) * smoothstep(0.0, 0.5, tight);
  vec3 own = vec3(at.x, at.y + more.x, more.z);
  float lit = more.y;
  float trace = floor(13.0 * (p.y / u_slats.w + 0.5));
  if (u_signal.x > 0.0 && u_sand.x < 1.0) signalLine(own, look, lit, trace, jitter);
  if (u_sand.x > 0.0) hourglassSand(own, look, lit, trace, jitter, true);
  if (u_systems.x > 0.0) buildSystems(own, look, lit, jitter);
  vec3 world = pos + u_layX * own.x + u_layY * own.y + u_layZ * own.z;
  // Keep the wordmark and controls legible above the bowl on narrow screens.
  if (u_sand.x > 0.0 && u_aspect < 1.0 && own.y > 0.0) {
    vec4 clip = u_viewProj * vec4(world, 1.0);
    lit *= 1.0 - 0.82 * smoothstep(0.55, 0.89, clip.y / clip.w);
  }
  lit *= 1.0 - smoothstep(dusk.x, dusk.y, distance(world, u_station));
  return Spot(world, u_layZ, look, lit, -1.0, 1.0);
}

// flown is how far through its flight from A to B the particle is, and
// facet the way the surface under it faces (not normalised).
struct Rest {
  vec3 world;
  vec3 facet;
  vec4 look;
  float lit;
  float exposure;
  float flown;
};

// Where a point of a formation with bars on a ball is while the bars
// have risen only so far: one off the ball is in a bar, and as much
// nearer the ball.
vec3 risen(vec3 p, vec2 rise) {
  float out_ = length(p);
  if (rise.x <= 0.0 || out_ <= rise.x * 1.001) return p;
  return p * (rise.x + (out_ - rise.x) * rise.y) / out_;
}

// Where a particle rests right now, between its place in the formation it
// leaves (A) and in the one it joins (B). Per formation it has a position,
// a look and three more numbers (see scenes.js); the id seeds what else is
// random about it.
Rest rest(vec3 posA, vec4 lookA, vec3 moreA, vec3 posB, vec4 lookB, vec3 moreB, uint id) {
  vec3 jitter = vec3(hash(id), hash(id + 7919u), hash(id + 104729u)) - 0.5;

  Spot a;
  if (lookA.w == LIP_TAG) {
    // The lip drifts and flows less than the water.
    lookA.w = 0.5;
    a = Spot(lipPoint(posA), vec3(0.0, 0.0, 1.0), lookA, 1.0, -1.0, 1.0);
  } else if (u_funnelA.y > 0.0) {
    a = onWall(posA, lookA, moreA, u_scaleA, u_posA, u_funnelA, u_lightA);
  } else if (u_ruleA.w > 0.0) {
    a = ruled(posA, lookA, moreA, u_scaleA, u_posA, u_ruleA, u_duskA, id);
  } else if (u_slats.x > 0.5) {
    a = slatted(posA, lookA, moreA, u_scaleA, u_posA, u_duskA, jitter);
  } else {
    a = placed(risen(posA, u_rise.xy), lookA, moreA, u_spin.x, u_scaleA, u_posA, u_pulseA, u_duskA);
  }
  vec3 world = a.world;
  vec3 facet = normalize(a.facet);
  vec4 look = a.look;
  float lit = a.lit * a.seam;
  float exposure = u_lightA.z;
  float flown = 0.0;
  float transit = 0.0;
  float still = 0.0;
  if (u_morph > 0.0) {
    Spot b;
    if (u_funnelB.y > 0.0) b = onWall(posB, lookB, moreB, u_scaleB, u_posB, u_funnelB, u_lightB);
    else if (u_ruleB.w > 0.0) b = ruled(posB, lookB, moreB, u_scaleB, u_posB, u_ruleB, u_duskB, id);
    else if (u_slats.y > 0.5) b = slatted(posB, lookB, moreB, u_scaleB, u_posB, u_duskB, jitter);
    else {
      b = placed(risen(posB, u_rise.zw), lookB, moreB, u_spin.y, u_scaleB, u_posB, u_pulseB, u_duskB);
    }
    vec3 to = b.world;
    // Particles leave when the formation they are in says they are due, or
    // else in the order the next formation fills up. One the camera is
    // about to reach on its way to the next stop leaves ahead of it, so the
    // camera passes no particle and none joins from behind it.
    float due = a.due < 0.0 ? b.look.z : a.due;
    // The dark end of a funnel holds on, in the next formation's order:
    // it has the shortest way to go, and would be there, lit, long before
    // the camera.
    if (u_funnelA.y > 0.0 && a.due < 0.0) due = u_hold + 0.5 * (1.0 - u_hold) * due;
    float start = due * u_stagger;
    if (u_lead.y > 0.0) start = min(start, max(0.0, (u_lead.x - world.z) * u_lead.y));
    // The later a particle is due, the further it has to go. Where the
    // cloud parts it is the other way round: the first to leave run to the
    // far end.
    float span = mix(u_flight.x, u_flight.y, u_part > 0.5 && u_part < 1.5 ? 1.0 - due : due);
    float e = smoothstep(start, min(1.0, start + span), u_morph);
    // They circle the axis on the way, all in the same direction, so a
    // morph is a whirlpool and nothing cuts through the middle. They travel
    // along the axis first and close in on it last.
    if (u_wring.y > 0.0) {
      // Unless A is a room that is wrung into B. Then nothing leaves its
      // place in the room. The room stands, and its far end is turned
      // about the axis, the nearer the end the further: the last of it
      // curls, which is the shape that is coming. That end closes to B's
      // waist, and the walls behind it, from there back, to the flare of
      // one of B's halves, so the room is a funnel with the camera in
      // it. That funnel draws out ahead of the camera, down to
      // B's size, and stands up on its waist where B stands. A particle is
      // somewhere round the funnel, along it and out from its axis all the
      // while, and slides along its wall from where the room left it to
      // its place in B, through the waist if that is in the other half.
      vec3 axis = u_ruleB.xyz * u_scaleB;
      float size = length(axis) * u_ruleB.w;
      axis = normalize(axis);
      vec3 hinge = normalize(cross(vec3(0.0, 0.0, 1.0), axis) + vec3(1e-5, 0.0, 0.0));
      float upright = acos(clamp(axis.z, -1.0, 1.0));
      // Where it is in the room, and where its place is in B laid back
      // along the room.
      vec3 home = about(to - u_posB, hinge, -upright);
      vec3 from = vec3(atan(world.y, world.x), length(world.xy), (world.z - u_wring.x) / u_wring.y);
      vec3 goal = vec3(atan(home.y, home.x), length(home.xy), home.z / size);
      float twisted = smoothstep(0.0, 0.5, u_morph);
      float drawn = smoothstep(0.12, 0.62, u_morph);
      float stood = smoothstep(0.45, 0.9, u_morph);
      float begin = 0.45 + 0.22 * due + 0.06 * (jitter.x + 0.5);
      e = smoothstep(begin, begin + 0.27, u_morph);
      // Once the funnel draws out, the turn runs back through the whole
      // room, and all of the racks are wound into it.
      float turned = 1.0 - smoothstep(0.0, mix(u_wringB.z, 1.3, drawn), from.z);
      // What is wound is bent, too. The room is square across: its walls
      // and its floor are flat. Bent, a wall is as far from the axis all
      // the way up as it is at the camera's height, so a rack curves
      // round the axis with the wall of the funnel, and its minis with
      // it. The far end bends as it turns, and the rest as it is wound in.
      vec2 flat_ = abs(world.xy);
      float curved = pow(pow(flat_.x, 6.0) + pow(flat_.y, 6.0), 1.0 / 6.0);
      from.y = mix(from.y, curved, twisted * mix(turned, 1.0, drawn));
      float round_ = from.x + u_wring.w * turned * turned * twisted;
      round_ += (mod(goal.x - round_ + 3.14159265, TAU) - 3.14159265) * e;
      float along = mix(from.z, goal.z, e);
      // How far out the funnel's wall is there, and how far out of it, or
      // into it, the particle is.
      float wall = length(vec2(u_wringB.x, u_wringB.y * along));
      float off = mix(from.y / u_wring.z, goal.y / length(vec2(u_wringB.x, u_wringB.y * goal.z)), e);
      float out_ = mix(from.y, off * wall, clamp(1.6 * drawn - 0.6 * from.z, 0.0, 1.0));
      float reach = u_wring.y * pow(size / u_wring.y, drawn);
      vec3 waist = mix(vec3(u_posB.xy, u_wring.x), u_posB, drawn);
      world = waist + about(vec3(out_ * cos(round_), out_ * sin(round_), along * reach), hinge, upright * stood);
    } else if (u_pour.y > 0.0) {
      // Or A, a formation of straight lines, is drawn into B, a ball that
      // stands where A's middle is (the two are carried along together,
      // see stage.js). No grain leaves its line for the open air, and
      // none runs out of A's ends: every one of them ends up on the ball.
      // The two halves are reeled in toward the middle, the upper one
      // down its lines and the lower one up them, at the one pace and as
      // far as the scroll has taken them (u_pour.x), so A grows shorter
      // from both its ends. A grain runs until it is as far along the
      // axis as the lines meet the ball, one a little nearer the middle
      // and the next a little further from it (u_pour.zw), so the sheet
      // is not cut off along a line; one that is nearer than that already
      // stays where it is. Over the last of its way (u_pour.y) it is
      // drawn onto the ball, and there it lands: the middle of A swells
      // into the ball first. From there it glides over the ball to its
      // place, on round the axis the way its line was taking it and up or
      // down the ball, and the further it has to go the longer it takes
      // (u_glide at most). So the ball is covered from the two bands the
      // lines meet it in, a grain at a time, and is round all the while.
      vec4 rule = u_ruleA;
      float begun = ruledAlong(posA, rule, id);
      float half_ = begun < 0.0 ? -1.0 : 1.0;
      float level = half_ * min(abs(begun), mix(u_pour.z, u_pour.w, hash(id + 53u)));
      float way = abs(begun - level);
      // One that is there already takes as long to land as any.
      float lands = max(way, u_pour.y);
      float landed = smoothstep(lands - u_pour.y, lands, u_pour.x);
      float along = begun - half_ * min(u_pour.x, way);
      // Its colour comes in with it: it is the one it had before it ran in.
      a = ruledAt(posA, lookA, moreA, u_scaleA, u_posA, rule, u_duskA, along, begun, id);
      vec3 off = a.world - u_posA;
      vec3 place = to - u_posB;
      float ball = length(place);
      // Where it lands and where its place is, as the way from the ball's
      // middle: how far from the axis's upper end, and how far round it.
      vec3 axis = normalize(rule.xyz * u_scaleA);
      vec3 side = normalize(cross(axis, vec3(0.0, 0.0, 1.0)) + vec3(1e-5, 0.0, 0.0));
      vec3 fore = cross(side, axis);
      vec3 landing = normalize(ruledPoint(posA, moreA, rule, level) * u_scaleA);
      vec3 before = ruledPoint(posA, moreA, rule, level + 0.2 * half_) * u_scaleA;
      vec3 home = place / ball;
      vec2 down = vec2(acos(clamp(dot(landing, axis), -1.0, 1.0)), acos(clamp(dot(home, axis), -1.0, 1.0)));
      vec2 round_ = vec2(atan(dot(landing, fore), dot(landing, side)), atan(dot(home, fore), dot(home, side)));
      // The way round its line was taking it, and a little way back
      // rather than nearly all the way round.
      float coming = round_.x - atan(dot(before, fore), dot(before, side));
      float winds = sin(coming) < 0.0 ? -1.0 : 1.0;
      float turn_ = winds * (mod(winds * (round_.y - round_.x) + 2.2, TAU) - 2.2);
      float far_ = abs(down.y - down.x) + 0.2 * abs(turn_) * sin(0.5 * (down.x + down.y));
      float glide = u_glide * clamp(far_ / 3.0, 0.1, 1.0);
      float glided = clamp((u_pour.x - lands) / glide, 0.0, 1.0);
      // It slows into its place.
      e = glided * (1.6 - 0.6 * glided);
      float tip = mix(down.x, down.y, e);
      float about_ = round_.x + turn_ * e;
      vec3 on = ball * (axis * cos(tip) + sin(tip) * (side * cos(about_) + fore * sin(about_)));
      on = mix(on, place, smoothstep(0.9, 1.0, e));
      off *= mix(1.0, ball / max(length(off), 1e-4), landed);
      world = u_posA + (glided > 0.0 ? on : off);
      // On the ball it is lit as the ball is: its surface is what it lies
      // on. The grains that were at A's ends, where they are unseen any
      // other time, stay so on their way in, and those behind them are
      // faint: the end that comes into sight is soft, not a rim.
      facet = normalize(mix(normalize(a.facet), normalize(world - u_posA), landed));
      look = a.look;
      float soft = mix(0.12, 0.45, smoothstep(0.0, 0.6, u_pour.x));
      a.lit = mix(a.lit * smoothstep(0.0, soft, 1.0 - abs(begun) / rule.w), b.lit, landed);
      a.seam = 1.0;
      // It does not tumble.
      still = 1.0;
    } else if (u_part > 2.5) {
      // Or A, a ball, is unrolled flat about one place on it, and B is
      // made of the ground it becomes (see u_ground). Where a dot is on
      // the ball: how far round it from that place, which way, and how
      // high over it. The ball's radius grows without end, and the dot
      // keeps its way over it and its height.
      vec3 up = u_ground.xyz;
      vec3 out_ = a.world - u_posA;
      float far = max(length(out_), 1e-5);
      float cosine = clamp(dot(out_, up) / far, -1.0, 1.0);
      vec3 side = out_ / far - cosine * up;
      side /= max(length(side), 1e-5);
      float arc = u_ground.w * acos(cosine);
      float high = far - u_ground.w;
      float flat_ = smoothstep(u_unroll.x, u_unroll.y, u_morph);
      float bend = arc * (1.0 - flat_) / u_ground.w;
      float reach = bend < 1e-3 ? arc * (1.0 - bend * bend / 6.0) : arc * sin(bend) / bend;
      float sunk = bend < 1e-3 ? arc * bend * 0.5 : arc * (1.0 - cos(bend)) / bend;
      vec3 normal = up * cos(bend) + side * sin(bend);
      vec3 ground = u_posA + u_ground.w * up;
      vec3 laid = ground + side * reach - up * sunk + normal * high;
      // One whose place in B is near where it is on the flat ground goes
      // there. Any other goes dark first and is in its place after.
      float stays = step(distance(ground + side * arc + up * high, to), u_gather.w);
      float begun = mix(u_gather.x, u_gather.y, b.look.z);
      if (stays < 0.5) begun = max(begun, u_unroll.w);
      e = smoothstep(begun, begun + u_gather.z, u_morph);
      world = stays > 0.5 ? mix(laid, to, e) : (u_morph < u_unroll.w ? laid : to);
      // What is over the horizon is not seen, as long as there is one.
      float over = smoothstep(-0.02, 0.08, dot(normal, normalize(u_viewer - laid)));
      a.lit *= mix(1.0, over, smoothstep(0.0, 0.06, u_morph) * (1.0 - flat_));
      a.lit *= mix(1.0 - smoothstep(u_unroll.z, u_unroll.w, u_morph), 1.0, stays);
      facet = normalize(facet + normal - out_ / far);
      // It does not tumble.
      still = 1.0;
    } else if (u_part > 1.5) {
      // Or they fly straight there.
      world = mix(world, to, e);
      still = 1.0 - smoothstep(0.0, 0.3, distance(a.world, to));
    } else if (u_part > 0.5) {
      // Or the next formation is one the cloud parts into: then each
      // particle steps aside to its place across the axis first and runs
      // on along it after, so the middle opens and stays open.
      float aside = 1.0 - (1.0 - e) * (1.0 - e);
      world = vec3(mix(world.xy, to.xy, aside), mix(world.z, to.z, e * e));
    } else {
      float angle = atan(world.y, world.x);
      angle += u_swirl * mod(u_swirl * (atan(to.y, to.x) - angle), TAU) * e;
      world = vec3(mix(length(world.xy), length(to.xy), e * e) * vec2(cos(angle), sin(angle)), mix(world.z, to.z, e));
    }
    facet = mix(facet, normalize(b.facet), e);
    look = mix(look, b.look, e);
    // The seam is lifted over the end of the morph, by when the stream has
    // come to a stop (see stage.js), so the next formation is whole.
    lit = mix(a.lit, b.lit * b.seam, e) * mix(a.seam, 1.0, smoothstep(0.8, 1.0, u_morph));
    exposure = mix(exposure, u_lightB.z, e);
    flown = e;
    // One that stays where it is does not tumble.
    transit = sin(e * 3.14159265) * (1.0 - still);
  }

  // Drift at rest, a tumble in transit.
  if (look.w != 0.0) world += look.w * u_wave * drift(world, u_time);
  // Less of one where the cloud parts, so the two halves keep their shape,
  // and where a room is wrung, so its wall does.
  if (transit != 0.0) {
    float tumble = u_turbulence * (u_part > 0.5 || u_wring.y > 0.0 ? 0.35 : 1.0);
    world += transit * tumble * (drift(world * 1.9 + jitter * 3.0, u_time * 2.0 + 4.0) + jitter);
  }
  return Rest(world, facet, look, lit, exposure, flown);
}

// A corner of the solid water under formation A, a funnel: the wall with
// its swell, a little behind the particles. p is the corner's place around
// the funnel, in radians, and along it.
vec3 surfacePoint(vec2 p) {
  float sigma = p.y * TAU;
  float radius = bore(p.y) * (1.0 - swellAt(p.x, sigma).x) * (1.0 + u_crest.w);
  float theta = p.x + u_wall.w * sigma;
  vec2 across = turn(axisAt(p.y) + radius * vec2(cos(theta), sin(theta)), u_roll);
  vec3 world = u_posA + vec3(across, u_funnelA.x - p.y * u_funnelA.y) * u_scaleA;
  return world + u_wave * drift(world, u_time);
}

// How far the flow field has carried a particle off its resting place. Its
// state is the way it has drifted (xyz) and how far through this outing it
// is (w, 0 to 1): it eases out along the drift and then back home, so it
// is never seen to vanish in mid-air or to jump.
vec3 carried(vec4 state) {
  return state.xyz * smoothstep(0.0, 0.3, state.w) * (1.0 - smoothstep(0.5, 1.0, state.w));
}

// How close a point is to the pointer on screen: 1 under it, 0 far away.
float nearPointer(vec4 clip, out vec2 away) {
  away = (clip.xy / max(clip.w, 1e-4) - u_pointer) * vec2(u_aspect, 1.0);
  return clip.w > 0.0 ? exp(-dot(away, away) / (u_pointerRadius * u_pointerRadius)) : 0.0;
}
`;

// The rays: a second light, behind the camera, that shines into the world
// through gaps that drift slowly, like sunlight through broken cloud. What
// gets through is a handful of shafts with the dark between them, which is
// what the eye reads as beams: they show in the air (see BEAM_FS) and land
// on the water as patches of light. Seen from near where they start, they
// run away from the viewer and close in on the place they are aimed at.
const GOBO = `
// Where the rays start; the way they point, and the cosine of the angle
// from that way to their edge; and the distance at which they have halved.
uniform vec3 u_rays;
uniform vec4 u_rayBeam;
uniform float u_rayReach;
// How bright a patch of their light on a surface is, how many shafts there
// are across them, the share of them that is dark, and how far the gaps
// have drifted.
uniform vec4 u_gobo;
// How much of the lamp's light a surface between two shafts loses, and how
// soft a shaft's edge is (0 sharp; the higher, the more the shafts run
// into one another).
uniform vec2 u_rayShade;
// What the rays see: how far the first solid body is from where they
// start, along every line from there, as a depth picture drawn with
// u_shadowProj. u_shadowLook is how much of it there is (0 no bodies) and
// how far behind a body's surface its shadow starts for a particle; u_clip
// is the nearest and the furthest a depth picture reaches.
uniform highp sampler2D u_shadow;
uniform mat4 u_shadowProj;
uniform vec2 u_shadowLook;
uniform vec2 u_clip;

// How far along the view a depth picture's value is.
float depthAway(float depth) {
  return 2.0 * u_clip.x * u_clip.y / (u_clip.x + u_clip.y - (2.0 * depth - 1.0) * (u_clip.y - u_clip.x));
}

// The share of the rays that gets to a place: none of them where a body
// stands between it and where they start, more than slack in front of it.
float rayPast(vec3 world, float slack) {
  if (u_shadowLook.x <= 0.0) return 1.0;
  vec4 clip = u_shadowProj * vec4(world, 1.0);
  if (clip.w <= 0.0) return 1.0;
  vec2 at = clip.xy / clip.w * 0.5 + 0.5;
  if (min(at.x, at.y) < 0.0 || max(at.x, at.y) > 1.0) return 1.0;
  float first = depthAway(textureLod(u_shadow, at, 0.0).r);
  return 1.0 - u_shadowLook.x * step(first + slack, clip.w);
}

float goboGrit(vec2 p) {
  return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float goboCloud(vec2 p) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  f = f * f * (3.0 - 2.0 * f);
  return mix(
    mix(goboGrit(i), goboGrit(i + vec2(1.0, 0.0)), f.x),
    mix(goboGrit(i + vec2(0.0, 1.0)), goboGrit(i + vec2(1.0, 1.0)), f.x),
    f.y);
}

// Whether a place lies in a shaft (0 to 1), with the direction the rays
// reach it from, how far inside them it is (0 outside, 1 well inside) and
// how much of their light is left there. The gaps are the same all the
// way along a line from where the rays start, which makes a shaft. A body
// in the way takes the light that is left (see rayPast).
float rayShaft(vec3 world, float slack, out vec3 away, out float inside, out float left) {
  away = world - u_rays;
  float d2 = dot(away, away);
  away *= inversesqrt(max(d2, 1e-6));
  vec3 axis = u_rayBeam.xyz;
  float along = dot(away, axis);
  inside = smoothstep(u_rayBeam.w, mix(u_rayBeam.w, 1.0, 0.6), along);
  left = inside / (1.0 + d2 / (u_rayReach * u_rayReach));
  if (inside <= 0.0) return 0.0;
  left *= rayPast(world, slack);
  vec3 x = normalize(cross(axis, vec3(0.0, 1.0, 0.0)));
  vec2 at = u_gobo.y * vec2(dot(away, x), dot(away, cross(x, axis))) / max(along, 0.25);
  float gaps = 0.65 * goboCloud(at + u_gobo.w) + 0.35 * goboCloud(at * 2.3 - 1.7 * u_gobo.w + 5.2);
  return smoothstep(u_gobo.z, u_gobo.z + u_rayShade.y, gaps);
}

// How much of the rays' light reaches a place in the air.
float rayLight(vec3 world, out vec3 away) {
  float inside;
  float left;
  return rayShaft(world, 0.03, away, inside, left) * left;
}
`;

// The world's main light is a lamp with a beam, a spotlight. A particle is
// a small facet of the surface it lies on: it is as bright as it faces the
// lamp, brighter inside the beam, dimmer the further the lamp is and in the
// shadow of a wave, and it flashes when it mirrors the lamp into the lens.
// The lamp and the waves stay where they are while the particles run
// through them, so a particle lights up and dims on its way.
export const LAMP_GLSL = `
${GOBO}
uniform vec3 u_eye;
// Where the lamp is; the way its beam points, and the cosine of the angle
// from that way to the beam's edge; and the distance at which its light has
// halved.
uniform vec3 u_lamp;
uniform vec4 u_beam;
uniform float u_lampReach;
// The share of the lamp's light that falls outside its beam, the share
// that reaches a face turned away from it, how bright a flash is, and how
// far a facet is turned from its surface (0 not at all).
uniform vec4 u_lampLook;
// How dark the shadow of a funnel's wave is (0 no shadow, 1 black).
uniform float u_lampShadow;

// The way a particle faces: the way of the surface under it, turned a
// little. In flight it tumbles, so it faces any way.
vec3 facing(Rest particle, uint id) {
  vec3 tumble = vec3(hash(id + 11u), hash(id + 12u), hash(id + 13u)) * 2.0 - 1.0;
  float loose = u_lampLook.w + 2.0 * sin(particle.flown * 3.14159265);
  return normalize(particle.facet + loose * tumble);
}

// How much of the lamp's light a facet gives back (0 to 1), the direction
// from it to the lamp, and its flash. walled is the share of the particle
// that is on formation A's wall, where a wave between it and the lamp
// shades it.
float lamp(vec3 world, vec3 facet, float walled, out vec3 toLamp, out float flash) {
  toLamp = u_lamp - world;
  float d2 = dot(toLamp, toLamp);
  toLamp *= inversesqrt(max(d2, 1e-6));
  float inside = smoothstep(u_beam.w, mix(u_beam.w, 1.0, 0.6), -dot(toLamp, u_beam.xyz));
  float reach = mix(u_lampLook.x, 1.0, inside) / (1.0 + d2 / (u_lampReach * u_lampReach));
  float shadow = u_lampShadow * walled;
  if (shadow > 0.0 && u_funnelA.y > 0.0) {
    // Three places on the way from the lamp, short of the particle itself,
    // which lies on the wall.
    float open = 1.0;
    for (int j = 0; j < 3; j++) {
      vec3 at = mix(u_lamp, world, 0.45 + 0.17 * float(j));
      open *= smoothstep(-0.05, 0.2, room((at - u_posA) / u_scaleA, u_funnelA));
    }
    reach *= mix(1.0, open, shadow);
  }
  vec3 mirror = normalize(toLamp + normalize(u_eye - world));
  flash = u_lampLook.z * reach * pow(max(dot(facet, mirror), 0.0), 48.0);
  float lit = reach * mix(u_lampLook.y, 1.0, max(dot(facet, toLamp), 0.0));
  // Where a shaft of the rays lands, it lights the faces turned to it,
  // and between two shafts the surface is in their shade: the light on
  // the water is in patches, which is how the eye tells that the shafts
  // in the air reach it.
  if (u_gobo.x + u_rayShade.x > 0.0) {
    vec3 away;
    float inside;
    float left;
    float shaft = rayShaft(world, u_shadowLook.y, away, inside, left);
    lit *= 1.0 - u_rayShade.x * inside * (1.0 - shaft);
    lit += u_gobo.x * shaft * left * max(dot(facet, -away), 0.0);
  }
  return lit;
}
`;

// The shafts of the rays in the air. Dust in the air gives back a little
// of the light that passes it, so the eye sees the light itself wherever
// it gets: through the gaps (see GOBO), and, in a funnel, not behind a
// wave, whose shadow cuts a shaft off. Every pixel looks along its line of
// sight, as far as the shafts are looked for or to the funnel's wall, and
// adds up the light at a number of places on it. A solid body ends the
// line of sight too (u_sight is how far the first one is, as the camera
// sees it), and one between a place and where the rays start keeps them
// off it, so the bodies cut their own shafts out of the light. Drawn
// small and blurred (see world-gl.js): a shaft has no sharp edge.
export const BEAM_FS = `
precision highp float;
precision highp sampler2D;
${WALL}
${GOBO}
uniform vec3 u_eye;
uniform vec3 u_forward;
uniform vec3 u_right;
uniform vec3 u_up;
// The tangent of half the view, across and up.
uniform vec2 u_tan;
uniform vec3 u_posA;
uniform vec3 u_scaleA;
uniform vec2 u_funnelA;
// How bright the shafts are, from how far in front of the camera to how
// far they are looked for (world units), and at how many places.
uniform vec4 u_shaft;
uniform highp sampler2D u_sight;
// The title that hangs in the air: its letters, where their middle is,
// half their size, and how much of them is there.
uniform sampler2D u_letters;
uniform vec3 u_lettersAt;
uniform vec2 u_lettersHalf;
uniform float u_lettersFade;

// The share of the rays that a letter of the title takes on their way to
// a place in the air behind it. Only the air shows it: on the water the
// shadow of a letter lands stretched out of shape.
float lettered(vec3 p) {
  float gone = (u_lettersAt.z - u_rays.z) / (p.z - u_rays.z);
  if (u_lettersHalf.x <= 0.0 || gone <= 0.0 || gone >= 1.0) return 0.0;
  vec2 at = (mix(u_rays, p, gone).xy - u_lettersAt.xy) / u_lettersHalf;
  if (abs(at.x) > 1.0 || abs(at.y) > 1.0) return 0.0;
  return textureLod(u_letters, vec2(at.x, -at.y) * 0.5 + 0.5, 1.0).a * u_lettersFade;
}
in vec2 v_screen;
out vec4 o_color;

void main() {
  vec3 ray = normalize(u_forward + v_screen.x * u_tan.x * u_right + v_screen.y * u_tan.y * u_up);
  float sight = 1e9;
  if (u_shadowLook.x > 0.0) {
    sight = depthAway(textureLod(u_sight, v_screen * 0.5 + 0.5, 0.0).r) / dot(ray, u_forward);
  }
  // Every pixel starts a little further on than its neighbour, which
  // turns the steps into a grain the blur takes away.
  float dice = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
  float stride = (u_shaft.z - u_shaft.y) / u_shaft.w;
  bool walled = u_funnelA.y > 0.0;
  float sum = 0.0;
  for (int i = 0; i < 40; i++) {
    if (float(i) >= u_shaft.w) break;
    float reached = u_shaft.y + (float(i) + dice) * stride;
    if (reached > sight) break;
    vec3 p = u_eye + ray * reached;
    // The wall ends the line of sight.
    if (walled && room((p - u_posA) / u_scaleA, u_funnelA) < 0.0) break;
    vec3 away;
    float light = rayLight(p, away);
    if (light < 0.004) continue;
    // A wave between where the rays start and here keeps them off,
    // where there is no picture of what they see to tell.
    float open = 1.0;
    for (int j = 0; walled && j < 2; j++) {
      vec3 at = mix(u_rays, p, 0.45 + 0.3 * float(j));
      open *= smoothstep(-0.05, 0.15, room((at - u_posA) / u_scaleA, u_funnelA));
    }
    light *= mix(open, 1.0, u_shadowLook.x) * (1.0 - lettered(p));
    sum += light;
  }
  // The square root, which keeps the dark end of eight bits fine.
  o_color = vec4(vec3(sqrt(clamp(sum * stride * u_shaft.x, 0.0, 1.0))), 1.0);
}`;

export const FLOW_GLSL = `
${SIMPLEX_4D}
// How much of the cloud flows (0 none, 1 all of it), how fast (world units
// per second), the field's spatial frequency, and its time.
uniform vec4 u_field;
// Outings per second, and how much the pointer adds to the flowing share.
uniform float u_decay;
uniform float u_stir;
uniform float u_dt;

// One step of a particle's state (see carried).
vec4 flowStep(vec4 state, Rest particle) {
  if (state.w >= 1.0) {
    // It is home again, and the next outing starts.
    return vec4(0.0, 0.0, 0.0, fract(state.w));
  }
  // The globe and blinds follow their formation exactly. Keep aging any
  // drift left over from the previous scene, including on a reverse scroll.
  if (particle.look.w == 0.0) return vec4(state.xyz, state.w + u_dt * u_decay);
  vec3 p = particle.world + carried(state);
  float share = u_field.x;
  if (u_stir != 0.0) {
    vec2 away;
    share += u_stir * nearPointer(u_viewProj * vec4(p, 1.0), away);
  }
  // Noise over the resting cloud decides which patches of it flow.
  float picked = simplexNoise4d(vec4(particle.world * 0.7, u_field.w + 1.0));
  float strength = smoothstep(1.0 - 2.0 * clamp(share, 0.005, 1.0), 1.0, picked);
  // Most of the cloud is not picked, and where the field carries nothing
  // off, it is not asked which way: its noise is most of this step's work.
  float pull = u_dt * strength * u_field.y * particle.look.w;
  if (pull != 0.0) {
    vec3 q = p * u_field.z;
    vec3 flow = vec3(
      simplexNoise4d(vec4(q, u_field.w)),
      simplexNoise4d(vec4(q + 1.0, u_field.w)),
      simplexNoise4d(vec4(q + 2.0, u_field.w)));
    state.xyz += normalize(flow + 1e-5) * pull;
  }
  state.w += u_dt * u_decay;
  return state;
}
`;

// The water under a funnel's particles: a solid surface that hides what is
// behind it, strewn with fine dust. A million particles cannot cover a
// wave, so the wave itself carries the grains too fine to be particles:
// specks drawn on it, lit by the same lamp, running down it with the same
// stream. The particles ride on top of them as the grains that catch the
// eye. SURFACE_GLSL works out a corner of the surface and the light on it.
export const SURFACE_GLSL = `
uniform vec3 u_forward;
uniform float u_fog;
uniform float u_fogStart;
uniform float u_reveal;
// The dust's own measure of the wall: how many world units once around
// the funnel and its length are, and how far the stream has carried the
// dust along each.
uniform vec4 u_dustAt;

out vec3 v_world;
out vec2 v_wall;
// How much light falls on the dust here, its tint, and how high up a wave
// it is (0 in a trough, 1 on a crest).
out vec3 v_dust;

void surface(vec2 p) {
  v_world = surfacePoint(p);
  v_wall = p * u_dustAt.xy - u_dustAt.zw;
  // The way the surface faces, into the funnel.
  vec3 around = surfacePoint(p + vec2(0.02, 0.0)) - v_world;
  vec3 down = surfacePoint(p + vec2(0.0, 0.004)) - v_world;
  vec3 toLamp;
  float flash;
  float lit = lamp(v_world, normalize(cross(around, down)), 1.0, toLamp, flash);

  float sigma = p.y * TAU;
  float ridge;
  float crest = smoothstep(0.0, 1.0, 0.5 + 0.5 * swellAt(p.x, sigma, ridge).x / max(u_swell.x, 1e-3));
  crest *= mix(1.0 - u_ridgeLook.x, 1.0, smoothstep(-0.7, 0.5, ridge));
  float tint = streakAt(p.x, p.y);
  lit = max(lit * mix(1.0 - u_hollow, 1.0, crest), tint * u_streakLight);
  lit *= smoothstep(0.0, 0.04, p.y) * (1.0 - smoothstep(u_lightA.x, u_lightA.y, p.y));
  lit *= exp(-u_fog * max(0.0, dot(v_world - u_eye, u_forward) - u_fogStart));
  // The intro grows the funnel out of its eye, like its particles.
  float order = (1.0 - p.y) * 0.8 + 0.1;
  lit *= smoothstep(order, order + 0.15, u_reveal * 1.15);
  v_dust = vec3(lit, tint, crest);
  gl_Position = u_viewProj * vec4(v_world, 1.0);
}
`;

// The surface thins out through a screen-door pattern as its particles
// leave for the next formation (u_solid, 1 to 0), so nothing pops. In
// front of a letter of the title it opens the same way, so a wave that
// rises between the camera and the title closes around the letters and
// never covers them. So it does where its grains are out of focus (nearer
// the camera than u_open.y, and fully open at u_open.x): what is behind
// shows through the discs.
//
// The dust is one speck to a cell of a grid over the wall. The grid is as
// fine as keeps a cell a few pixels wide wherever the wall is on screen:
// two grids, one twice as fine as the other, fade into each other with the
// distance. More cells hold a speck on a crest than in a trough, so a wave
// thins out into the dark the way it does in a photograph of sand.
export const SURFACE_FS = `
precision highp float;
uniform float u_solid;
uniform vec3 u_eye;
uniform vec3 u_forward;
uniform vec2 u_open;
uniform sampler2D u_letters;
uniform vec3 u_lettersAt;
uniform vec2 u_lettersHalf;
uniform float u_lettersFade;
// The dust: the share of the cells that hold a speck on a crest, how
// bright a speck is, how many pixels wide a cell is at least, and the
// share of the crest's specks a trough keeps.
uniform vec4 u_dust;
uniform vec3 u_white;
uniform vec3 u_purple;
in vec3 v_world;
in vec2 v_wall;
in vec3 v_dust;
out vec4 o_color;

vec3 dice(vec2 p) {
  vec3 q = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
  q += dot(q, q.yxz + 33.33);
  return fract((q.xxy + q.yzz) * q.zyx);
}

// The specks of the grid whose cells are 2^level world units wide: how
// bright the one at this point of the wall is, if there is one.
float specks(float level, float share) {
  float cell = exp2(level);
  vec2 at = v_wall / cell;
  // The grid repeats every 16 world units, which is further than the wall
  // goes, so the stream can carry it on for ever (see u_dustAt).
  vec3 d = dice(mod(floor(at), 16.0 / cell) + level * vec2(71.0, 13.0));
  if (d.z > share) return 0.0;
  // Most specks are dim and a few are bright.
  float bright = 0.25 + 0.75 * pow(fract(d.z * 61.7 / max(share, 1e-3)), 3.0);
  return bright * smoothstep(0.2, 0.08, length(fract(at) - 0.2 - 0.6 * d.xy));
}

void main() {
  float solid = u_solid * smoothstep(u_open.x, u_open.y, dot(v_world - u_eye, u_forward));
  if (u_lettersHalf.x > 0.0 && v_world.z > u_lettersAt.z && v_world.z < u_eye.z) {
    vec3 hit = u_eye + (v_world - u_eye) * ((u_lettersAt.z - u_eye.z) / (v_world.z - u_eye.z));
    // The opening is the letter itself.
    vec2 at = (hit.xy - u_lettersAt.xy) / u_lettersHalf;
    if (abs(at.x) < 1.0 && abs(at.y) < 1.0) {
      float letter = textureLod(u_letters, vec2(at.x, -at.y) * 0.5 + 0.5, 1.0).a * u_lettersFade;
      solid *= 1.0 - smoothstep(0.25, 0.6, letter);
    }
  }
  float grid = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
  if (grid >= solid) discard;

  float dust = 0.0;
  if (u_dust.x > 0.0 && v_dust.x > 0.002) {
    // How much of the wall a pixel covers here, in world units across.
    vec2 dx = dFdx(v_wall);
    vec2 dy = dFdy(v_wall);
    float pixel = sqrt(max(abs(dx.x * dy.y - dx.y * dy.x), 1e-12));
    float level = log2(pixel * u_dust.z);
    float share = u_dust.x * mix(u_dust.w, 1.0, v_dust.z);
    dust = mix(specks(floor(level), share), specks(floor(level) + 1.0, share), fract(level));
    dust *= v_dust.x * u_dust.y;
  }
  o_color = vec4(mix(u_white, u_purple, v_dust.y) * dust, 1.0);
}`;

// A corner of a formation's solid bodies (see rackSolids in scenes.js),
// placed in the world like the formation's particles. A body is black: it
// is there to hide what is behind it, and the particles on it are what is
// seen. It hides only what is more than u_body.y world units behind its
// surface, because its own particles do not keep still: they drift, and
// the flow field carries them, and one that sinks under the surface must
// not go out. So a corner is drawn where it is on screen, and that much
// further from the eye.
export const SOLID_GLSL = `
// Whose bodies these are: formation A's (0) or B's (1).
uniform float u_bodyOf;
// How much of the body is there yet, and how far behind its surface it
// starts to hide things.
uniform vec2 u_body;
uniform vec3 u_eye;

void solid(vec3 p) {
  bool second = u_bodyOf > 0.5;
  vec3 scale = second ? u_scaleB : u_scaleA;
  float spin = second ? u_spin.y : u_spin.x;
  vec3 world = (second ? u_posB : u_posA) + vec3(turn(p.xy, spin), p.z) * scale;
  gl_Position = u_viewProj * vec4(world + normalize(world - u_eye) * u_body.y, 1.0);
}
`;

// A body comes and goes with its formation, pixel by pixel.
export const SOLID_FS = `
precision highp float;
uniform vec2 u_body;
out vec4 o_color;

void main() {
  float grid = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
  if (grid >= u_body.x) discard;
  o_color = vec4(0.0, 0.0, 0.0, 1.0);
}`;

// A particle keeps its mix of fine and coarse grain across the story and recap.
const GRAIN_SIZE = `
uniform float u_maxSize;
float grainSize(uint id, float diameter) {
  return min(diameter, u_maxSize) * (0.28 + 0.72 * pow(hash(id + 31u), 1.5));
}`;

// A particle as a solid grain: a small lit sphere that hides what is behind
// it, which is what gives the cloud weight. The lens focuses past
// `u_lens.y` world units: a nearer grain is out of focus, and is drawn by a
// second pass as a soft disc that lets what is behind it through.
export const GRAIN_GLSL = `
${GRAIN_SIZE}
uniform vec3 u_forward;
uniform vec3 u_right;
uniform vec3 u_up;
// A grain's diameter in pixels at one world unit from the camera.
uniform float u_grain;
uniform float u_gain;
uniform float u_fog;
uniform float u_fogStart;
uniform float u_reveal;
uniform float u_pointerForce;
uniform vec3 u_white;
uniform vec3 u_purple;
// The lens: the blur's diameter in pixels per unit of defocus (1 / distance
// - 1 / u_lens.y), the distance nearer than which a grain is out of focus,
// the largest blur in pixels, and how many particles, from the first, turn
// into discs when they blur. The others shrink away instead: near the
// camera the cloud is spread thin on screen, and a share of it as wide
// discs covers as much. u_discLight is how much of its light a disc keeps
// as it spreads.
uniform vec4 u_lens;
uniform float u_discLight;
// The title's letters, to tell the grains in front of them: its texture,
// its centre, its half size (zero while there is no title) and its fade.
uniform sampler2D u_letters;
uniform vec3 u_lettersAt;
uniform vec2 u_lettersHalf;
uniform float u_lettersFade;
// A pixel across, as a share of the screen.
uniform vec2 u_pixel;

out vec3 v_color;
out float v_size;
// The direction to the lamp, as the camera sees it.
out vec3 v_lamp;
// A disc's opacity, and the share of its radius its edge fades over.
out vec2 v_disc;

// How much of a letter stands behind a point, seen from the camera.
float letterBehind(vec3 world) {
  if (u_lettersHalf.x <= 0.0 || world.z <= u_lettersAt.z || world.z >= u_eye.z) return 0.0;
  vec3 hit = u_eye + (world - u_eye) * ((u_lettersAt.z - u_eye.z) / (world.z - u_eye.z));
  vec2 at = (hit.xy - u_lettersAt.xy) / u_lettersHalf;
  if (abs(at.x) > 1.0 || abs(at.y) > 1.0) return 0.0;
  return textureLod(u_letters, vec2(at.x, -at.y) * 0.5 + 0.5, 0.0).a * u_lettersFade;
}

// Works out a particle as a sharp grain, or as a disc: sets its colour and
// where its centre is on screen, and returns its diameter in pixels.
// Order is when the intro reveals it (0 to 1).
float grain(Rest particle, vec4 state, float order, uint id, bool disc) {
  vec3 world = particle.world + carried(state);
  float depth = dot(world - u_eye, u_forward);
  float dist = max(depth, 1e-3);
  float blur = min(u_lens.x * max(0.0, 1.0 / dist - 1.0 / u_lens.y), u_lens.z);
  // Reject sharp grains before doing the work for all four disc corners.
  gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
  if (depth < 0.02 || particle.lit <= 0.0 || (disc && blur <= 0.5)) return 1.0;

  // A solid grain cannot fade, so it shrinks instead: where a funnel's
  // light dies, with the intro, and just before it reaches the lens.
  float present = smoothstep(0.0, 0.25, particle.lit);
  present *= smoothstep(order, order + 0.15, u_reveal * 1.15);
  if (present < 0.01) return 1.0;
  float lens = smoothstep(0.08, 0.4, dist);
  float size = grainSize(id, u_grain / dist) * present;
  // Only the veil over the title is finer. Use its original tag (see
  // rest), so a grain regains its full size as it leaves the veil.
  if (a_lookA.w == LIP_TAG) size *= mix(0.55, 1.0, particle.flown);

  if (disc) {
    // A disc is as wide as the grain and its blur, and spreads the
    // grain's light over itself.
    float sharp = max(size, 1.0);
    size = sharp + blur;
    float alpha = lens * min(1.0, u_discLight * sharp / size);
    if (alpha < 0.004) return 1.0;
    v_disc = vec2(alpha, clamp(blur / size, 0.2, 0.9));
  } else {
    // A grain going out of focus is handed to the disc pass, or shrinks.
    if (float(id) < max(u_lens.w, 1.0)) {
      if (blur > 0.5) return 1.0;
    } else size *= 1.0 - smoothstep(0.0, 6.0, blur);
    size *= lens;
    // Grains smaller than a pixel are drawn as one pixel, and only as
    // many of them as cover the same area, so the distance does not turn
    // solid.
    if (size < 1.0) {
      if (hash(id + 977u) > size * size) return 1.0;
      size = 1.0;
    }
  }

  vec4 clip = u_viewProj * vec4(world, 1.0);
  if (u_pointerForce != 0.0) {
    vec2 away;
    float push = u_pointerForce * nearPointer(clip, away);
    clip.xy += normalize(away + 1e-5) * push * clip.w / vec2(u_aspect, 1.0);
  }
  // Nor is a grain drawn that is off the screen with all of its width, or
  // nearer or further than the view reaches. Most of a cloud the camera
  // stands in is, and most particles are no disc.
  vec2 edge = clip.w * (1.0 + (size + 2.0) * u_pixel);
  if (abs(clip.x) > edge.x || abs(clip.y) > edge.y || abs(clip.z) > clip.w) return 1.0;
  v_size = size;

  vec3 toLamp;
  float flash;
  float lit = lamp(world, facing(particle, id), 1.0 - particle.flown, toLamp, flash);
  float light = (max(particle.look.x * lit, particle.look.y * u_streakLight) + flash) * particle.lit * particle.exposure * u_gain;
  light *= exp(-u_fog * max(0.0, dist - u_fogStart));
  // More light than a colour can show washes it out toward white, so a
  // purple grain gets no more than shows it at its fullest.
  v_color = mix(u_white, u_purple, particle.look.y) * mix(light, min(light, 1.0), particle.look.y);
  // Against the letters a white grain would vanish and an unlit one would
  // be a black speck: in front of one, grains are shades of grey whatever
  // the light, so a wave crossing the title reads as a veil.
  v_color = mix(v_color, vec3(0.6 + 0.25 * hash(id + 211u)), letterBehind(world));
  v_lamp = vec3(dot(toLamp, u_right), dot(toLamp, u_up), -dot(toLamp, u_forward));
  gl_Position = clip;
  return size;
}
`;

// The last formation projects onto the page instead of through a single
// perspective camera. Each tile has a centre and size in CSS pixels.
export const RECAP_VS = `#version 300 es
precision highp float;
${REST_GLSL}
${GRAIN_SIZE}
layout(location = 0) in vec3 point;
layout(location = 1) in vec4 ink;
layout(location = 5) in vec3 normal;
uniform vec4 u_tiles[9];
uniform vec2 u_screen;
uniform float u_eyeHeight;
uniform float u_progress, u_offset;
uniform float u_dpr;
uniform vec3 u_white, u_purple;
out vec3 v_color;
out vec3 v_lamp;
out float v_size;
flat out vec4 v_mark;

void main() {
  uint id = uint(gl_VertexID);
  int tile = int(ink.w);
  v_mark = vec4(0.0);
  vec4 box = u_tiles[tile];
  box.y -= u_offset;
  gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
  if (u_progress == 1.0 && abs(box.y - u_screen.y * 0.5) > (u_screen.y + box.w) * 0.5) return;

  float seed = hash(id + 193u);
  float delay = u_stagger * seed;
  if (u_progress <= delay) return;
  float phase = smoothstep(delay, 1.0 - u_stagger + delay, u_progress);
  vec3 jitter = vec3(hash(id), hash(id + 7919u), hash(id + 104729u)) - 0.5;
  vec3 logo = vec3(0.0);
  vec4 silver = vec4(0.0);
  float lit = 1.0;
  if (phase < 1.0) buildSystems(logo, silver, lit, jitter);

  vec3 p = point;
  vec4 look = ink;
  float unit = min(box.z, box.w);
  float t = u_time;
  vec2 drift = sin(t * (vec2(7.0, 9.0) + 4.0 * jitter.z) + TAU * jitter.xy);
  if (tile == 0) {
    // The vortex leaves its eye clear for the two lines of type.
    float f = jitter.x + 0.5;
    float a = TAU * jitter.y + 1.7 * f + 0.48 * t;
    float fold = sin(3.0 * a - 5.0 * f - t) + 0.45 * sin(9.0 * a - 17.0 * f);
    float r = 0.35 + 0.34 * f + 0.045 * fold + jitter.z * 0.027;
    p.xy = r * vec2(cos(a), sin(a)) * box.zw;
    look.x = (0.13 + 0.7 * pow(seed, 3.0)) * smoothstep(0.33, 0.47, r);
    look.y = smoothstep(0.45, 0.85, sin(2.0 * a - 4.0 * f - t)) * step(0.15, jitter.z);
  } else if (tile == 1) {
    // Spread the outer rings into the top and bottom, leaving the sides inset.
    vec2 wood = point.xy * vec2(0.30, 0.40) + normalize(point.xy) * vec2(0.08, 0.075);
    wood.x += 0.035 * (length(point.xy) - 0.8);
    // Grains slide back and forth along the rings without turning the cut.
    wood += vec2(-wood.y, wood.x) * (0.035 * drift.x);
    p.xy = wood * box.zw;
    lit = smoothstep(0.30, 0.37, length(wood * vec2(1.0, 1.04)));
    look.x *= 0.72 + seed;
  } else if (tile == 2) {
    // Crop the right quarter of the mini at the card edge, past both USB ports.
    float angle = -0.24 + 0.06 * sin(t);
    p.xz = turn(p.xz, angle);
    p.yz = turn(p.yz, 0.23);
    float size = min(box.z * 1.12, box.w * 1.38);
    p.xy *= size;
    p.x += box.z * 0.5 - size * 0.285;
    look.x *= (0.45 + seed) * (1.1 - 0.54 * normal.x);
    lit = step(0.0, turn(normal.xz, angle).y + normal.y);
  } else if (tile == 3) {
    p.xz = turn(p.xz, t * 0.24);
    lit = step(0.0, p.z);
    look.x *= 0.52 + 0.65 * seed - 0.28 * p.x + 0.18 * p.y;
    // The card's bottom edge cuts the rotating globe through its centre.
    p.xy *= min(box.z * 0.46, box.w * 0.94);
    p.y -= box.w * 0.5;
  } else if (tile == 4) {
    Spot funnel = ruled(point, ink, normal, vec3(1.0), vec3(0.0), u_ruleA, vec2(30.0, 40.0), id);
    p = funnel.world;
    // Map the flow axis to the card diagonal, with the waist at its centre.
    float along = dot(p.xy, u_ruleA.xy);
    float across = dot(p.xy, vec2(u_ruleA.y, -u_ruleA.x));
    float width = mix(0.025, 0.052, smoothstep(140.0, 175.0, box.z)) + 0.036 * smoothstep(180.0, 350.0, box.z);
    p.xy = (vec2(0.20 * along) + vec2(1.0, -1.0) * width * across) * box.zw;
    look = funnel.look;
    lit = funnel.lit * funnel.seam;
  } else if (tile == 5) {
    float row = floor(seed * 13.0);
    float x = jitter.x + 0.015 * drift.x;
    float peak = signalPeak(x, row);
    p.xy = vec2(x, -0.36 + 0.028 * row + 0.45 * peak + 0.017 * jitter.z) * box.zw;
    look.xy = vec2(0.5 + 0.55 * jitter.y, smoothstep(0.08, 0.65, peak));
  } else if (tile == 6) {
    float row = floor(seed * 16.0) - 7.5;
    // Fit the opening to both lines of type. Keep it rounder in narrow tiles.
    float curve = mix(0.22, 0.6, smoothstep(160.0, 320.0, box.z));
    float edge = (u_eyeHeight + 5.0) / box.w * pow(max(0.0, 1.0 - 4.0 * jitter.x * jitter.x), curve);
    float y = sign(row) * length(vec2(row * 0.048, edge));
    p.xy = vec2(jitter.x, y + 0.008 * sin(t * 2.0 + row + 8.0 * jitter.x)) * box.zw;
    look.xy = vec2(0.55 + 0.6 * jitter.z, step(0.77, sin(row * 4.0 + jitter.x * 5.0)));
  } else if (tile == 7) {
    // At icon size the extruded sides would fill in the fine cutouts.
    int group = logoGroup(jitter);
    vec4 mark = logoSample(group, jitter.x + 0.5);
    float count = float(u_logoBoxes.length());
    float size = min(box.z / (1.2 * count + 0.8), box.w * 0.84);
    vec2 uv = mark.xy + drift * (0.26 / size);
    p.xy = (uv - 0.5 + vec2(1.2 * (float(group) - (count - 1.0) * 0.5), 0.0)) * size;
    v_mark = vec4(uv.x, 1.0 - uv.y, size * u_dpr, float(group));
    look.xy = vec2(0.82 + 0.4 * jitter.z, step(0.85, seed));
    lit = 1.0;
  } else {
    p.x = jitter.z;
    hourglassSand(p, look, lit, floor(seed * 13.0), jitter, false);
    p.xy *= unit * 1.55;
    look.x *= 1.5;
  }
  if (tile != 7) p.xy += drift * 0.55;
  // Fade just inside rounded corners, including on short landscape screens.
  vec2 edge = box.zw * 0.5 - abs(p.xy);
  float radius = min(24.0, unit * 0.14);
  float fade = tile >= 1 && tile <= 4 ? 1.0 : radius * 0.56;
  lit *= smoothstep(0.0, fade, radius - length(max(vec2(radius) - edge, 0.0)));
  float tint = clamp(mix(silver.y, look.y, phase), 0.0, 1.0);
  float light = mix(1.7 * silver.x, max(look.x, tint * 0.94) * lit, phase);
  if (light < 0.025) return;
  // Start at the projected surface of the logo, not its flattened silhouette.
  vec2 start = u_screen * 0.5 + logo.xy * vec2(1.0, -1.0) * u_screen.y / (1.0 - logo.z / u_station.z);
  vec2 end = box.xy + p.xy * vec2(1.0, -1.0);
  vec2 at = mix(start, end, phase);
  gl_Position = vec4((at / u_screen - 0.5) * vec2(2.0, -2.0), -mix(logo.z, 0.12 * p.z, phase), 1.0);
  v_size = max(1.0, grainSize(id, u_maxSize));
  gl_PointSize = v_size;
  v_lamp = normalize(vec3(-0.45, 0.6, 1.0));
  v_color = mix(u_white, u_purple, tint) * min(light, 1.0);
}`;

// The music button looks into a small viewport on the same canvas.
export const WAVE_VS = `#version 300 es
precision highp float;
${HASH}
${GRAIN_SIZE}
uniform vec2 u_wave;
uniform vec3 u_white, u_purple;
out vec3 v_color;
out vec3 v_lamp;
out float v_size;

void main() {
  uint id = uint(gl_VertexID);
  float x = fract(float(id) * 0.618034 + u_wave.x * 0.18);
  float phase = 10.0 * x - 4.6 * u_wave.x;
  float envelope = sin(3.141593 * x);
  float y = envelope * u_wave.y * (0.45 * sin(phase) + 0.09 * sin(2.0 * phase + 0.8));
  y += (hash(id + 13u) - 0.5) * (0.04 + 0.08 * envelope) * u_wave.y;
  gl_Position = vec4(2.0 * x - 1.0, y, 0.0, 1.0);
  v_size = max(1.0, grainSize(id, u_maxSize));
  gl_PointSize = v_size;
  v_lamp = normalize(vec3(-0.45, 0.6, 1.0));
  v_color = mix(u_white, u_purple, smoothstep(0.46, 0.8, hash(id))) * (0.45 + 0.55 * hash(id + 71u));
}`;

export const GRAIN_FS = `
precision highp float;
in vec3 v_color;
in float v_size;
in vec3 v_lamp;
#ifdef RECAP
uniform highp sampler2D u_logos;
uniform float u_progress;
flat in vec4 v_mark;
#endif
out vec4 o_color;

void main() {
  vec2 p = gl_PointCoord * 2.0 - 1.0;
  float r2 = dot(p, p);
  if (r2 > 1.0) discard;
  float coverage = 1.0;
#ifdef RECAP
  // As the marks settle, clip the drifting grains to the original SVG ink.
  if (v_mark.z > 0.0) {
    vec2 uv = v_mark.xy + (gl_PointCoord - 0.5) * v_size / v_mark.z;
    float ink = 0.0;
    if (all(lessThan(abs(uv - 0.5), vec2(0.5)))) {
      vec2 pixel = uv * 255.0 + 0.5;
      pixel.y += 64.0 * ${LOGO_COUNT}.0 + v_mark.w * 256.0;
      ink = textureLod(u_logos, pixel / vec2(textureSize(u_logos, 0)), 0.0).a;
    }
    coverage = mix(1.0, ink, smoothstep(0.8, 1.0, u_progress));
    if (coverage == 0.0) discard;
  }
#endif
  // A grain is a small sphere lit by the lamp; the smallest are too few
  // pixels to shade.
  vec3 normal = vec3(p.x, -p.y, sqrt(1.0 - r2));
  float diffuse = max(dot(normal, v_lamp), 0.0);
  float specular = pow(max(dot(normal, normalize(v_lamp + vec3(0.0, 0.0, 1.0))), 0.0), 32.0);
  float ball = smoothstep(2.0, 6.0, v_size);
  o_color = vec4(coverage * v_color * mix(1.0, 0.4 + 0.6 * diffuse + 0.3 * specular, ball), 1.0);
}`;

// A grain out of focus: a flat disc with a soft edge. `u_cover` is how much
// of what is behind it a disc hides (0 adds its light to it, 1 covers it).
export const DISC_FS = `
precision highp float;
in vec3 v_color;
in vec2 v_disc;
in vec2 v_corner;
uniform float u_cover;
out vec4 o_color;

void main() {
  float alpha = v_disc.x * smoothstep(1.0, 1.0 - v_disc.y, length(v_corner));
  if (alpha < 0.003) discard;
  o_color = vec4(v_color * alpha, alpha * u_cover);
}`;

// The glow of the lit cloud: the light its grains scatter into the air
// around them, which is what makes a lit wave read as a body of light and
// not as loose white dots. The picture of the grains is drawn small and
// blurred, once a little and once a lot, and GLOW_FS adds both over the
// picture. BLUR_FS is one pass of the blur, along one axis. The small
// pictures hold the square root of the light, so that a faint glow does
// not fall into bands.
export const BLUR_FS = `
precision highp float;
uniform sampler2D u_picture;
// One texel of the picture along the axis the blur runs, and whether the
// picture already holds square roots (1) or the light itself (0).
uniform vec2 u_step;
uniform float u_coded;
in vec2 v_screen;
out vec4 o_color;

vec3 light(vec2 uv) {
  vec3 c = texture(u_picture, uv).rgb;
  return u_coded > 0.5 ? c * c : c;
}

void main() {
  vec2 uv = v_screen * 0.5 + 0.5;
  // A Gaussian over six texels each way, read between texels, where the
  // sampler averages two of them.
  vec3 sum = light(uv) * 0.1964825501511404;
  sum += (light(uv + u_step * 1.411764705882353) + light(uv - u_step * 1.411764705882353)) * 0.2969069646728344;
  sum += (light(uv + u_step * 3.2941176470588234) + light(uv - u_step * 3.2941176470588234)) * 0.09447039785044732;
  sum += (light(uv + u_step * 5.176470588235294) + light(uv - u_step * 5.176470588235294)) * 0.010381362401148057;
  o_color = vec4(sqrt(sum), 1.0);
}`;

export const GLOW_FS = `
precision highp float;
precision highp int;
${HASH}
// The picture blurred a little, and a lot.
uniform sampler2D u_near;
uniform sampler2D u_wide;
// How much of each is added.
uniform vec2 u_glow;
uniform float u_film;
in vec2 v_screen;
out vec4 o_color;

void main() {
  vec2 uv = v_screen * 0.5 + 0.5;
  vec3 near = texture(u_near, uv).rgb;
  vec3 wide = texture(u_wide, uv).rgb;
  // Already one pixel wide: subdue midtones so adjacent flecks are less
  // likely to read as a single large grain, without dulling the peaks.
  uvec2 pixel = uvec2(gl_FragCoord.xy);
  float noise = 2.0 * hash((pixel.y << 16u) | pixel.x) - 1.0;
  float grain = noise * mix(0.6, 1.0, abs(noise)) * u_film;
  vec3 glow = near * near * u_glow.x + wide * wide * u_glow.y;
  o_color = vec4(glow + max(grain, 0.0), abs(grain));
}`;
