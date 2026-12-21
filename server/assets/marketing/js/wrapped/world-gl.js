/*
 * Tuist Wrapped: the WebGL2 renderer, on plain WebGL2 (see stage.js for the
 * world it draws). It draws the cloud one of two ways (`RENDER.solid`):
 *
 * - Solid grains, the default: every particle a small sphere in the depth
 *   buffer, lit by the world's lamp, so near grains hide far ones and the
 *   title behind them (steps 0, 2, 4 and 5 below, with the grains drawn in
 *   place of step 3).
 * - Soft additive points with depth of field, which shine through each
 *   other (steps 0 to 4).
 *
 * Per frame:
 *   0. The flow field moves every particle's offset from its resting place
 *      (a transform-feedback pass; nothing is read back or laid out in JS).
 *      Where a particle rests is the costly part of every pass over the
 *      cloud, so this one writes that out too, and the passes that draw
 *      the grains read it (see RESTED).
 *   1. Points in front of the title are drawn into a half-size offscreen
 *      target as wide soft sprites (the veil).
 *   2. The solid surface or bodies under the particles, where the formation has
 *      one, is drawn into the depth buffer, so a wave hides the cloud and
 *      the title behind it. It is black but for the fine dust on it.
 *   3. The cloud is drawn additively, each point sized by its distance and
 *      its defocus (depth of field), dimmed by fog.
 *   4. The title, a textured quad standing in the world, is drawn over it
 *      as far as the veil lets it through, so waves of the cloud pass in
 *      front of the letters.
 *   5. The glow: the picture of the cloud, taken after step 3, is drawn
 *      small and blurred, and added over the picture.
 *   6. The solid grains too near the lens to be in focus are drawn last, as
 *      soft discs over everything behind them.
 */

import { mulberry32, SOLID_STRIDE, STRIDE, SURFACE_STRIDE } from "./scenes.js";
import {
  BEAM_FS,
  BLUR_FS,
  DISC_FS,
  FLOW_GLSL,
  GLOW_FS,
  GRAIN_FS,
  GRAIN_GLSL,
  LAMP_GLSL,
  RECAP_VS,
  REST_GLSL,
  SOLID_FS,
  SOLID_GLSL,
  SURFACE_FS,
  SURFACE_GLSL,
  WAVE_VS,
} from "./shaders.js";
import { Stage, TITLE_COLOR } from "./stage.js";

// The texture unit every sampler reads, by its name in the shaders.
const UNITS = {
  u_letters: 0,
  u_text: 0,
  u_picture: 0,
  u_near: 0,
  u_mask: 1,
  u_wide: 1,
  u_foam: 2,
  u_relief: 3,
  u_shadow: 4,
  u_sight: 5,
  u_logos: 6,
};

// The width and height of the picture of what the rays see (see
// takeShadows).
const SHADOW_SIZE = 2048;

// The glow is the picture halved four times over. Two of the halvings are
// blurred: the one that is the glow close around the grains, and the one
// that is the glow far around them.
const GLOW_LEVELS = 4;
const GLOW_NEAR = 1;
const GLOW_WIDE = 3;

// One particle: where it stands in the formation it leaves (A) and in the
// one it joins (B), its state in the flow field, and its three more numbers
// in each formation (see scenes.js).
const ATTRIBUTES = `
layout(location = 0) in vec3 a_posA;
layout(location = 1) in vec4 a_lookA;
layout(location = 2) in vec3 a_posB;
layout(location = 3) in vec4 a_lookB;
layout(location = 4) in vec4 a_state;
layout(location = 5) in vec3 a_moreA;
layout(location = 6) in vec3 a_moreB;
`;

// What the flow pass writes out of every particle each frame, besides its
// state, and the passes that draw the grains read in place of working it
// out again: where it rests and how much light reaches it, the way the
// surface under it faces and how far through its flight it is, and its
// look. Its exposure follows from how far it has flown. The grain passes
// also read its original intro order and lip tag (a_lookA.zw) and state.
const RESTED = `
layout(location = 1) in vec4 a_lookA;
layout(location = 4) in vec4 a_state;
layout(location = 7) in vec4 a_rested;
layout(location = 8) in vec4 a_faced;
layout(location = 9) in vec4 a_looked;

Rest rested() {
  return Rest(a_rested.xyz, a_faced.xyz, a_looked, a_rested.w, mix(u_lightA.z, u_lightB.z, a_faced.w), a_faced.w);
}
`;

const FLOW_VS = `#version 300 es
precision highp float;
${ATTRIBUTES}
${REST_GLSL}
${FLOW_GLSL}
// Whether the field takes a step: a still world keeps its flow as it is.
uniform float u_flowing;
out vec4 v_state;
out vec4 v_rested;
out vec4 v_faced;
out vec4 v_looked;

void main() {
  Rest particle = rest(a_posA, a_lookA, a_moreA, a_posB, a_lookB, a_moreB, uint(gl_VertexID));
  if (u_flowing > 0.5) v_state = flowStep(a_state, particle);
  else v_state = a_state;
  v_rested = vec4(particle.world, particle.lit);
  v_faced = vec4(particle.facet, particle.flown);
  v_looked = particle.look;
  gl_Position = vec4(0.0);
}`;

const SURFACE_VS = `#version 300 es
precision highp float;
layout(location = 0) in vec2 a_position;
${REST_GLSL}
${LAMP_GLSL}
${SURFACE_GLSL}

void main() {
  surface(a_position);
}`;

// The surface as a shape alone, for a depth picture (see takeShadows).
const CAST_VS = `#version 300 es
precision highp float;
layout(location = 0) in vec2 a_position;
${REST_GLSL}

void main() {
  gl_Position = u_viewProj * vec4(surfacePoint(a_position), 1.0);
}`;

const SOLID_VS = `#version 300 es
precision highp float;
layout(location = 0) in vec3 a_position;
${REST_GLSL}
${SOLID_GLSL}

void main() {
  solid(a_position);
}`;

const FLOW_FS = `#version 300 es
precision highp float;
void main() {}`;

const GRAIN_VS = `#version 300 es
precision highp float;
${REST_GLSL}
${RESTED}
${LAMP_GLSL}
${GRAIN_GLSL}

void main() {
  uint id = uint(gl_VertexID);
  Rest particle = rested();
  gl_PointSize = grain(particle, a_state, a_lookA.z, id, false);
}`;

// A grain out of focus is a quad, one instance per particle, not a point: a
// point is dropped whole when its centre leaves the screen, which a wide
// disc at the screen's edge would show.
const DISC_VS = `#version 300 es
precision highp float;
${REST_GLSL}
${RESTED}
${LAMP_GLSL}
${GRAIN_GLSL}
out vec2 v_corner;

void main() {
  uint id = uint(gl_InstanceID);
  Rest particle = rested();
  float size = grain(particle, a_state, a_lookA.z, id, true);
  v_corner = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1)) * 2.0 - 1.0;
  gl_Position.xy += v_corner * size * u_pixel * gl_Position.w;
}`;

const POINT_VS = `#version 300 es
precision highp float;
${ATTRIBUTES}
${REST_GLSL}
uniform vec3 u_eye;
uniform vec3 u_forward;
uniform float u_pointSize;
uniform float u_focus;
uniform float u_aperture;
uniform float u_maxSize;
uniform float u_fog;
uniform float u_fogStart;
uniform float u_reveal;
uniform float u_pointerForce;
// Veil pass: only the points in front of the plane z = u_titleZ, drawn as
// wide soft sprites so their density, not single points, hides the title.
uniform float u_occlusion;
uniform float u_titleZ;
uniform float u_veilSize;
uniform float u_veil;

out float v_alpha;
out float v_size;
out float v_tint;

void main() {
  Rest particle = rest(a_posA, a_lookA, a_moreA, a_posB, a_lookB, a_moreB, uint(gl_VertexID));
  vec3 world = particle.world + carried(a_state);
  vec4 look = particle.look;
  float lit = particle.lit;
  float exposure = particle.exposure;

  float depth = dot(world - u_eye, u_forward);
  vec4 clip = u_viewProj * vec4(world, 1.0);

  // The pointer pushes nearby points aside, on screen.
  vec2 away;
  float push = u_pointerForce * nearPointer(clip, away);
  clip.xy += normalize(away + 1e-5) * push * clip.w / vec2(u_aspect, 1.0);

  float dist = max(depth, 1e-3);
  // Near points stay fine grains: only defocus makes a point large.
  float sharp = u_pointSize * min(3.0 / dist, 1.3);
  float size = sharp + u_aperture * abs(1.0 / dist - 1.0 / u_focus);
  float drawn = clamp(size, 1.0, u_maxSize);

  // Points fade out before they reach the lens, so flying through a cloud
  // never flashes, and fade in with the intro.
  float present = look.x * lit;
  present *= smoothstep(0.08, 0.4, dist);
  present *= smoothstep(a_lookA.z, a_lookA.z + 0.15, u_reveal * 1.15);

  float alpha = present * exposure;
  // A point smaller than a pixel is drawn as one dimmer pixel. A defocused
  // one spreads its light over its disc, but keeps more of it than physics
  // would, so foreground highlights stay visible as discs.
  alpha *= min(1.0, sharp * sharp);
  alpha *= pow(max(sharp, 1.0) / drawn, 0.8);
  alpha *= exp(-u_fog * max(0.0, dist - u_fogStart));
  alpha *= smoothstep(u_maxSize * 1.6, u_maxSize, size);

  bool hidden = depth < 0.02 || alpha < 0.002;
  if (u_occlusion > 0.5) {
    hidden = depth < 0.02 || world.z < u_titleZ;
    drawn = clamp(max(size, u_veilSize), 1.0, u_maxSize);
    alpha = present * u_veil;
  }

  gl_Position = hidden ? vec4(2.0, 2.0, 2.0, 1.0) : clip;
  gl_PointSize = drawn;
  v_alpha = alpha;
  v_size = drawn;
  v_tint = look.y;
}`;

const POINT_FS = `#version 300 es
precision highp float;
in float v_alpha;
in float v_size;
in float v_tint;
uniform vec3 u_white;
uniform vec3 u_purple;
uniform float u_occlusion;
out vec4 o_color;

void main() {
  vec2 uv = gl_PointCoord * 2.0 - 1.0;
  // Small points are soft dots; large ones are flat discs with a brighter
  // rim and a colour fringe, like out-of-focus highlights through a lens.
  float bokeh = smoothstep(5.0, 18.0, v_size);
  float fringe = 0.08 * bokeh;
  float edge = 1.0 - fringe;
  float soft = clamp(2.5 / v_size, 0.05, 1.0);
  float r = length(uv);
  vec3 disc = vec3(
    smoothstep(edge, edge - soft, length(uv - vec2(0.0, fringe))),
    smoothstep(edge, edge - soft, r),
    smoothstep(edge, edge - soft, length(uv + vec2(0.0, fringe))));
  if (u_occlusion > 0.5) {
    o_color = vec4((1.0 - smoothstep(0.0, 1.0, r)) * v_alpha);
    return;
  }
  float rim = 1.0 + 0.3 * bokeh * smoothstep(0.45, 0.95, r / edge);
  o_color = vec4(mix(u_white, u_purple, v_tint) * disc * rim * v_alpha, 1.0);
}`;

// The whole screen, for the glow.
const SCREEN_VS = `#version 300 es
precision highp float;
out vec2 v_screen;

void main() {
  v_screen = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1)) * 2.0 - 1.0;
  gl_Position = vec4(v_screen, 0.0, 1.0);
}`;

const TITLE_VS = `#version 300 es
precision highp float;
uniform mat4 u_viewProj;
uniform vec3 u_center;
uniform vec2 u_half;
out vec2 v_uv;

void main() {
  vec2 corner = vec2(float(gl_VertexID & 1), float(gl_VertexID >> 1)) * 2.0 - 1.0;
  v_uv = vec2(corner.x * 0.5 + 0.5, 0.5 - corner.y * 0.5);
  gl_Position = u_viewProj * vec4(u_center + vec3(corner * u_half, 0.0), 1.0);
}`;

const TITLE_FS = `#version 300 es
precision highp float;
in vec2 v_uv;
uniform sampler2D u_text;
uniform sampler2D u_mask;
uniform vec2 u_resolution;
uniform vec3 u_color;
uniform float u_fade;
// 1 draws only the solid part of the letters, for the depth buffer.
uniform float u_cut;
out vec4 o_color;

void main() {
  float alpha = texture(u_text, v_uv).a * u_fade;
  float mask = texture(u_mask, gl_FragCoord.xy / u_resolution).r;
  alpha *= 1.0 - smoothstep(0.1, 1.0, mask);
  if (u_cut > 0.5 && alpha < 0.5) discard;
  o_color = vec4(u_color * alpha, alpha);
}`;

const VECTORS = ["", "uniform1fv", "uniform2fv", "uniform3fv", "uniform4fv"];

// Sets a program's uniforms from plain values: a number, a vector or a 4x4
// matrix. Each is looked for by its name in the sources, the last first; a
// uniform none of them has keeps its value.
function setUniforms(gl, { list }, ...sources) {
  for (const [name, location, size] of list) {
    let value;
    for (let i = sources.length - 1; i >= 0 && value === undefined; i--) value = sources[i][name];
    if (value === undefined) continue;
    if (typeof value === "number") gl.uniform1f(location, value);
    else if (value.length === 16) gl.uniformMatrix4fv(location, false, value);
    else gl[VECTORS[value.length / size]](location, value);
  }
}

class GLWorld extends Stage {
  constructor(el, canvas, gl) {
    super(el, canvas, gl);
    this.pairs = new Map();
    this.boot();
  }

  init() {
    const gl = this.gl;
    // The programs are handed to the browser, which compiles them off the
    // page's thread, all at once where it can. Asking how one came out
    // waits for it, so nobody asks until they are done (see able).
    this.parallel = gl.getExtension("KHR_parallel_shader_compile");
    this.programs = [];
    this.linked = false;
    this.points = this.program(POINT_VS, POINT_FS);
    this.grains = this.program(GRAIN_VS, `#version 300 es${GRAIN_FS}`);
    this.mosaic = this.program(RECAP_VS, `#version 300 es\n#define RECAP${GRAIN_FS}`);
    this.wave = this.program(WAVE_VS, `#version 300 es${GRAIN_FS}`);
    this.discs = this.program(DISC_VS, `#version 300 es${DISC_FS}`);
    this.flow = this.program(FLOW_VS, FLOW_FS, ["v_state", "v_rested", "v_faced", "v_looked"]);
    // Every particle's drift and how far through its outing it is (see
    // carried in shaders.js), in two buffers: each frame the flow
    // field reads one and writes the other.
    const lives = mulberry32(2026);
    const states = new Float32Array(this.count * 4);
    for (let i = 3; i < states.length; i += 4) states[i] = lives();
    this.states = [0, 1].map(() => {
      const buffer = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      gl.bufferData(gl.ARRAY_BUFFER, states, gl.DYNAMIC_COPY);
      return buffer;
    });
    // What the flow pass works out of every particle besides (see RESTED):
    // three vectors, written each frame and read by the passes after it.
    this.rested = [0, 1, 2].map(() => {
      const buffer = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      gl.bufferData(gl.ARRAY_BUFFER, this.count * 16, gl.DYNAMIC_COPY);
      return buffer;
    });
    gl.bindBuffer(gl.ARRAY_BUFFER, null);
    this.current = 0;
    this.titles = this.program(TITLE_VS, TITLE_FS);
    this.water = this.program(SURFACE_VS, `#version 300 es${SURFACE_FS}`);
    this.bodies = this.program(SOLID_VS, `#version 300 es${SOLID_FS}`);
    this.cast = this.program(CAST_VS, FLOW_FS);
    this.blur = this.program(SCREEN_VS, `#version 300 es${BLUR_FS}`);
    this.glow = this.program(SCREEN_VS, `#version 300 es${GLOW_FS}`);
    this.beams = this.program(SCREEN_VS, `#version 300 es${BEAM_FS}`);
    this.maxPointSize = gl.getParameter(gl.ALIASED_POINT_SIZE_RANGE)[1];
    this.maxTextureSize = gl.getParameter(gl.MAX_TEXTURE_SIZE);
    this.quad = gl.createVertexArray();
    const target = () => ({ framebuffer: gl.createFramebuffer(), texture: gl.createTexture(), width: 0, height: 0 });
    this.mask = target();
    // The glow's pictures, each half the size of the one before, and for
    // the two that are blurred a second one of the same size to blur into.
    this.halvings = Array.from({ length: GLOW_LEVELS }, target);
    this.scratch = new Map([GLOW_NEAR, GLOW_WIDE].map((level) => [level, target()]));
    // The shafts of light, at the size of the smaller of the glow's two
    // blurred pictures' larger one, whose second picture they blur into.
    this.shafts = target();
    // Two depth pictures of the solid bodies: what the rays see of them,
    // and what the camera sees, as small as the shafts.
    this.shadow = target();
    this.sight = target();
    this.depthPicture(this.shadow, SHADOW_SIZE, SHADOW_SIZE);
    // Sample the SVGs while the shaders compile, rather than reading back
    // six canvases on the first frame of the build systems transition.
    gl.activeTexture(gl.TEXTURE0 + UNITS.u_logos);
    this.uploadLogos();
    gl.activeTexture(gl.TEXTURE0);
    // What a sampler reads while there is nothing for it to read.
    this.blank = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, this.blank);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(4));
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.bindTexture(gl.TEXTURE_2D, null);
    this.pairs.clear();
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
  }

  // Starts a program compiling and linking. Its uniforms are there once
  // `able` has found it linked.
  program(vertexSource, fragmentSource, feedback) {
    const gl = this.gl;
    const program = gl.createProgram();
    const shaders = [
      [gl.VERTEX_SHADER, vertexSource],
      [gl.FRAGMENT_SHADER, fragmentSource],
    ].map(([type, source]) => {
      const shader = gl.createShader(type);
      gl.shaderSource(shader, source);
      gl.compileShader(shader);
      gl.attachShader(program, shader);
      return shader;
    });
    if (feedback) gl.transformFeedbackVaryings(program, feedback, gl.SEPARATE_ATTRIBS);
    gl.linkProgram(program);
    const made = { program, shaders, uniforms: {}, list: [] };
    this.programs.push(made);
    return made;
  }

  // Whether every program is compiled and linked, which a browser that
  // can say so is asked without waiting. Then each is looked over once:
  // one that did not link throws what the compiler said.
  able() {
    if (this.linked) return true;
    const gl = this.gl;
    const done = (made) => gl.getProgramParameter(made.program, this.parallel.COMPLETION_STATUS_KHR);
    if (this.parallel && !this.programs.every(done)) return false;
    for (const made of this.programs) {
      if (!gl.getProgramParameter(made.program, gl.LINK_STATUS)) {
        const said = [...made.shaders.map((shader) => gl.getShaderInfoLog(shader)), gl.getProgramInfoLog(made.program)];
        throw new Error(said.filter(Boolean).join("\n"));
      }
      gl.useProgram(made.program);
      for (let i = 0; i < gl.getProgramParameter(made.program, gl.ACTIVE_UNIFORMS); i++) {
        const { name, size } = gl.getActiveUniform(made.program, i);
        const location = gl.getUniformLocation(made.program, name);
        made.uniforms[name] = location;
        made.list.push([name, location, size]);
        // A sampler keeps the unit it is given here.
        if (name in UNITS) gl.uniform1i(location, UNITS[name]);
      }
      // The compiled program holds what it needs of its shaders.
      made.shaders.forEach((shader) => gl.deleteShader(shader));
    }
    this.linked = true;
    return true;
  }

  // Makes a target a depth picture of this size: no colour, only how far
  // the nearest thing drawn into it is.
  depthPicture(target, width, height) {
    const gl = this.gl;
    if (target.width === width && target.height === height) return;
    Object.assign(target, { width, height });
    gl.bindTexture(gl.TEXTURE_2D, target.texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.DEPTH_COMPONENT24, width, height, 0, gl.DEPTH_COMPONENT, gl.UNSIGNED_INT, null);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.framebuffer);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.TEXTURE_2D, target.texture, 0);
    gl.drawBuffers([gl.NONE]);
    gl.readBuffer(gl.NONE);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.bindTexture(gl.TEXTURE_2D, null);
  }

  resize(width, height) {
    const gl = this.gl;
    if (this.canvas.width !== width || this.canvas.height !== height) {
      this.canvas.width = width;
      this.canvas.height = height;
    }
    // The veil is drawn at half the picture's size.
    const sized = [
      [this.mask, 0.5],
      [this.shafts, 0.5 ** (GLOW_NEAR + 1)],
    ];
    this.halvings.forEach((target, level) => {
      sized.push([target, 0.5 ** (level + 1)]);
      if (this.scratch.has(level)) sized.push([this.scratch.get(level), 0.5 ** (level + 1)]);
    });
    for (const [target, scale] of sized) {
      const targetWidth = Math.max(1, Math.round(width * scale));
      const targetHeight = Math.max(1, Math.round(height * scale));
      if (target.width === targetWidth && target.height === targetHeight) continue;
      Object.assign(target, { width: targetWidth, height: targetHeight });
      gl.bindTexture(gl.TEXTURE_2D, target.texture);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, targetWidth, targetHeight, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.bindFramebuffer(gl.FRAMEBUFFER, target.framebuffer);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, target.texture, 0);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.bindTexture(gl.TEXTURE_2D, null);
    this.depthPicture(this.sight, this.shafts.width, this.shafts.height);
  }

  // A full formation is 40 MB. Give input and rendering a turn between
  // copies, and never expose a partial formation to the camera.
  async uploadPoints(points, wanted) {
    const chunk = 1024 * 1024; // floats, 4 MiB per copy
    if (points.length <= chunk) return null;
    const gl = this.gl;
    const buffer = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
    gl.bufferData(gl.ARRAY_BUFFER, points.byteLength, gl.STATIC_DRAW);
    for (let start = 0; start < points.length; start += chunk) {
      if (start > 0) {
        await (globalThis.scheduler?.yield?.() ?? new Promise((resolve) => setTimeout(resolve, 0)));
        if (!wanted()) {
          gl.deleteBuffer(buffer);
          return null;
        }
        gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      }
      gl.bufferSubData(gl.ARRAY_BUFFER, start * points.BYTES_PER_ELEMENT, points.subarray(start, start + chunk));
      gl.bindBuffer(gl.ARRAY_BUFFER, null);
    }
    return buffer;
  }

  upload(points, surface, foam, relief, solids, buffer) {
    const gl = this.gl;
    if (!buffer) {
      buffer = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      gl.bufferData(gl.ARRAY_BUFFER, points, gl.STATIC_DRAW);
    }
    // Half floats, which every WebGL2 device can filter; a picture of the
    // wall repeats both ways (see maelstromWall in scenes.js).
    const picture = (wall) => {
      if (!wall) return null;
      const texture = gl.createTexture();
      gl.bindTexture(gl.TEXTURE_2D, texture);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA16F, wall.size, wall.size, 0, gl.RGBA, gl.FLOAT, wall.texels);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT);
      gl.bindTexture(gl.TEXTURE_2D, null);
      return texture;
    };
    const formation = {
      buffer,
      count: points.length / STRIDE,
      surface: null,
      solids: null,
      foam: picture(foam),
      relief: picture(relief),
    };
    if (solids) {
      const vao = gl.createVertexArray();
      const triangles = gl.createBuffer();
      gl.bindVertexArray(vao);
      gl.bindBuffer(gl.ARRAY_BUFFER, triangles);
      gl.bufferData(gl.ARRAY_BUFFER, solids, gl.STATIC_DRAW);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribPointer(0, SOLID_STRIDE, gl.FLOAT, false, SOLID_STRIDE * 4, 0);
      gl.bindVertexArray(null);
      formation.solids = { vao, buffer: triangles, count: solids.length / SOLID_STRIDE };
    }
    if (surface) {
      // Its corners, and its triangles as numbers into them (see indexed
      // in layout.js).
      const vao = gl.createVertexArray();
      const corners = gl.createBuffer();
      const elements = gl.createBuffer();
      gl.bindVertexArray(vao);
      gl.bindBuffer(gl.ARRAY_BUFFER, corners);
      gl.bufferData(gl.ARRAY_BUFFER, surface.vertices, gl.STATIC_DRAW);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribPointer(0, SURFACE_STRIDE, gl.FLOAT, false, SURFACE_STRIDE * 4, 0);
      gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, elements);
      gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, surface.indices, gl.STATIC_DRAW);
      gl.bindVertexArray(null);
      formation.surface = {
        vao,
        buffer: corners,
        elements,
        count: surface.indices.length,
        type: surface.indices instanceof Uint16Array ? gl.UNSIGNED_SHORT : gl.UNSIGNED_INT,
      };
    }
    gl.bindBuffer(gl.ARRAY_BUFFER, null);
    return formation;
  }

  dispose(name, formation) {
    for (const [key, vaos] of this.pairs) {
      if (!key.split("|").includes(name)) continue;
      vaos.forEach((set) => Object.values(set).forEach((vao) => this.gl.deleteVertexArray(vao)));
      this.pairs.delete(key);
    }
    this.gl.deleteBuffer(formation.buffer);
    this.gl.deleteTexture(formation.foam);
    this.gl.deleteTexture(formation.relief);
    for (const mesh of [formation.surface, formation.solids]) {
      if (!mesh) continue;
      this.gl.deleteVertexArray(mesh.vao);
      this.gl.deleteBuffer(mesh.buffer);
      if (mesh.elements) this.gl.deleteBuffer(mesh.elements);
    }
  }

  pair(from, to) {
    const key = `${from.name}|${to.name}`;
    let vaos = this.pairs.get(key);
    if (vaos) return vaos;
    const gl = this.gl;
    // Uploading a formation binds vertex arrays of its own, so both are
    // uploaded before these are built.
    const buffers = [from, to].map((stop) => this.formation(stop).buffer);
    const array = (divisor, fill) => {
      const vao = gl.createVertexArray();
      gl.bindVertexArray(vao);
      fill((buffer, location, size, stride, offset) => {
        gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
        gl.enableVertexAttribArray(location);
        gl.vertexAttribPointer(location, size, gl.FLOAT, false, stride, offset);
        gl.vertexAttribDivisor(location, divisor);
      });
      return vao;
    };
    // All of a particle's attributes (see ATTRIBUTES), for the flow pass
    // and for additive points.
    const whole = (state) =>
      array(0, (attribute) => {
        buffers.forEach((buffer, slot) => {
          attribute(buffer, slot * 2, 3, STRIDE * 4, 0);
          attribute(buffer, slot * 2 + 1, 4, STRIDE * 4, 12);
          attribute(buffer, 5 + slot, 3, STRIDE * 4, 28);
        });
        attribute(state, 4, 4, 0, 0);
      });
    // What the flow pass has worked out of it (see RESTED), for the grains:
    // per vertex, to draw them as points, and per instance (divisor 1), to
    // draw them as quads.
    const worked = (state, divisor) =>
      array(divisor, (attribute) => {
        attribute(buffers[0], 1, 4, STRIDE * 4, 12);
        attribute(state, 4, 4, 0, 0);
        this.rested.forEach((buffer, i) => attribute(buffer, 7 + i, 4, 0, 0));
      });
    vaos = this.states.map((state) => ({
      points: whole(state),
      grains: worked(state, 0),
      discs: worked(state, 1),
    }));
    gl.bindVertexArray(null);
    gl.bindBuffer(gl.ARRAY_BUFFER, null);
    this.pairs.set(key, vaos);
    return vaos;
  }

  uploadTitle(canvas) {
    const gl = this.gl;
    const texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, canvas);
    gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return texture;
  }

  disposeTitle(texture) {
    this.gl.deleteTexture(texture);
  }

  // One small lookup per icon, ordered top to bottom so a grain can keep
  // its latitude through the split. No second full-size particle buffer.
  uploadLogos() {
    const gl = this.gl;
    const canvas = document.createElement("canvas");
    canvas.width = canvas.height = 256;
    const ctx = canvas.getContext("2d", { willReadFrequently: true });
    const texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    // Keep the SVG silhouettes below the position samples for clipping the miniature logos.
    const maskStart = 64 * this.logos.length;
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, 256, maskStart + 256 * this.logos.length);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    const ink = new Uint32Array(256 * 256);
    const rim = new Uint32Array(ink.length);
    const samples = new Uint8Array(256 * 64 * 4);
    this.logos.forEach((logo, index) => {
      const scale = 256 / logo.viewBox.baseVal.width;
      ctx.setTransform(scale, 0, 0, scale, 0, 0);
      ctx.clearRect(0, 0, 256, 256);
      for (const path of logo.querySelectorAll("path")) {
        ctx.globalAlpha = Number(path.getAttribute("opacity") ?? 1);
        ctx.fill(new Path2D(path.getAttribute("d")));
      }
      const pixels = ctx.getImageData(0, 0, 256, 256).data;
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, maskStart + index * 256, 256, 256, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
      const alpha = (pixel) => pixels[4 * pixel + 3];
      let count = 0;
      let edges = 0;
      for (let i = 0; i < ink.length; i++) {
        if (alpha(i) <= 32) continue;
        ink[count++] = i;
        if (alpha(i) > 128 && Math.min(alpha(i - 1), alpha(i + 1), alpha(i - 256), alpha(i + 256)) <= 128) {
          rim[edges++] = i;
        }
      }
      // Extrude the contour, including the holes, but leave the fine
      // blueprint lines on the face. The last channel identifies the sides.
      for (let i = 0; i < samples.length; i += 4) {
        const side = i % 12 === 0;
        const rank = i / samples.length;
        const pixel = side ? rim[Math.floor(rank * edges)] : ink[Math.floor(rank * count)];
        samples[i] = pixel % 256;
        samples[i + 1] = 255 - (pixel >> 8);
        samples[i + 2] = alpha(pixel);
        samples[i + 3] = side ? 255 : 0;
      }
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, index * 64, 256, 64, gl.RGBA, gl.UNSIGNED_BYTE, samples);
    });
  }

  paint(frame) {
    const gl = this.gl;
    const { render, title, thin, count } = frame;
    const height = this.height;
    const grainMax = Math.min(this.maxPointSize, render.grainMax * height);
    if (frame.recap) return this.paintRecap(frame, grainMax);
    const vaos = this.pair(frame.from, frame.to);
    const solid = render.solid >= 0.5;
    // The foam and the ridges of the funnel on screen, for every shader
    // that stands particles on its wall.
    const walled = frame.walled ? this.formation(frame.walled) : null;
    gl.activeTexture(gl.TEXTURE0 + UNITS.u_foam);
    gl.bindTexture(gl.TEXTURE_2D, walled ? walled.foam : this.blank);
    gl.activeTexture(gl.TEXTURE0 + UNITS.u_relief);
    gl.bindTexture(gl.TEXTURE_2D, walled ? walled.relief : this.blank);
    // What the rays and the camera see of the solid bodies, for every
    // shader the rays light.
    if (frame.shadows > 0) this.takeShadows(frame);
    gl.activeTexture(gl.TEXTURE0 + UNITS.u_shadow);
    gl.bindTexture(gl.TEXTURE_2D, this.shadow.texture);
    gl.activeTexture(gl.TEXTURE0 + UNITS.u_sight);
    gl.bindTexture(gl.TEXTURE_2D, this.sight.texture);
    gl.activeTexture(gl.TEXTURE0);

    // 0. The flow field moves the particles, and where each rests is
    //    written out for the grains. A still world has no flow, but its
    //    grains are drawn from what this pass writes all the same.
    if (frame.flowing || solid) {
      const written = [this.states[1 - this.current], ...this.rested];
      gl.useProgram(this.flow.program);
      setUniforms(gl, this.flow, frame.rest, frame.field, { u_flowing: frame.flowing ? 1 : 0 });
      gl.bindVertexArray(vaos[this.current].points);
      written.forEach((buffer, i) => gl.bindBufferBase(gl.TRANSFORM_FEEDBACK_BUFFER, i, buffer));
      gl.enable(gl.RASTERIZER_DISCARD);
      gl.beginTransformFeedback(gl.POINTS);
      gl.drawArrays(gl.POINTS, 0, count);
      gl.endTransformFeedback();
      gl.disable(gl.RASTERIZER_DISCARD);
      written.forEach((_buffer, i) => gl.bindBufferBase(gl.TRANSFORM_FEEDBACK_BUFFER, i, null));
      this.current = 1 - this.current;
    }

    // `size` is the scale of the target drawn into: 1, or 0.5 for the veil.
    const setPoints = (size, veil) => {
      gl.useProgram(this.points.program);
      setUniforms(gl, this.points, frame.rest, frame.look, veil, {
        u_pointSize: render.pointSize * this.dpr * size * Math.pow(thin, 0.25) * frame.pointScale,
        u_focus: frame.focus,
        u_aperture: render.aperture * height * size,
        u_maxSize: Math.min(this.maxPointSize, render.maxBlur * height * size),
      });
      gl.bindVertexArray(vaos[this.current].points);
    };

    // Solid grains, sharp or as discs. A thinner cloud draws larger grains,
    // so every tier covers about as much; `frame.rest` carries the
    // brightness that makes up for it in additive points, which solid
    // grains do not need.
    const perUnit = height / (2 * Math.tan((frame.fov * Math.PI) / 360));
    // With the lens closed every corner of every disc would be discarded.
    const discs = solid && frame.lens > 0 ? Math.floor(count * Math.min(1, Math.max(0, render.discs))) : 0;
    const setGrains = (made) => {
      gl.useProgram(made.program);
      setUniforms(gl, made, frame.rest, frame.look, {
        u_grain: render.grain * perUnit * Math.sqrt(thin) * frame.grainReach,
        u_maxSize: grainMax,
        u_gain: render.grainLight / Math.sqrt(thin),
        u_lens: [render.lensBlur * height * frame.lens, render.focusNear, render.lensMax * height, discs],
        u_discLight: render.discLight,
        u_cover: render.discCover,
        u_pixel: [1 / this.width, 1 / height],
      });
      gl.bindTexture(gl.TEXTURE_2D, title ? title.texture : this.blank);
    };

    gl.blendFunc(gl.ONE, gl.ONE);
    gl.clearColor(0, 0, 0, 1);

    // 1. The veil: how much cloud stands in front of the title. Half the
    //    points at twice the weight are enough for a density.
    if (title && !solid) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, this.mask.framebuffer);
      gl.viewport(0, 0, this.mask.width, this.mask.height);
      gl.clear(gl.COLOR_BUFFER_BIT);
      setPoints(0.5, {
        u_occlusion: 1,
        u_titleZ: title.center[2],
        u_veilSize: render.veilSize * this.mask.height,
        u_veil: render.veil * 2 * thin,
      });
      gl.drawArrays(gl.POINTS, 0, count >> 1);
    }

    // 2. The solid surface, and the dust on it.
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.width, height);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.enable(gl.DEPTH_TEST);
    const surface = this.formation(frame.from).surface;
    if (surface && frame.solid > 0) {
      gl.disable(gl.BLEND);
      gl.useProgram(this.water.program);
      setUniforms(gl, this.water, frame.rest, frame.look, {
        u_solid: frame.solid,
        // Nothing is nearer than -1, so without discs it stays shut.
        u_open: discs > 0 ? [render.focusNear * 0.5, render.focusNear] : [-2, -1],
      });
      gl.bindTexture(gl.TEXTURE_2D, title ? title.texture : this.blank);
      gl.bindVertexArray(surface.vao);
      gl.drawElements(gl.TRIANGLES, surface.count, surface.type, 0);
      gl.enable(gl.BLEND);
    }
    // The solid bodies of the formation the cloud leaves and of the one it
    // joins, as far as each is there.
    [frame.from, frame.to].forEach((stop, which) => {
      const bodies = this.formation(stop).solids;
      if (!bodies || frame.bodies[which] <= 0 || (which === 1 && frame.to === frame.from)) return;
      gl.disable(gl.BLEND);
      gl.useProgram(this.bodies.program);
      setUniforms(gl, this.bodies, frame.rest, frame.look, {
        u_bodyOf: which,
        u_body: [frame.bodies[which], render.bodyDepth],
      });
      gl.bindVertexArray(bodies.vao);
      gl.drawArrays(gl.TRIANGLES, 0, bodies.count);
      gl.enable(gl.BLEND);
    });
    if (solid) {
      // 3. The cloud as solid grains, in the depth buffer with the surface.
      gl.disable(gl.BLEND);
      setGrains(this.grains);
      gl.bindVertexArray(vaos[this.current].grains);
      gl.drawArrays(gl.POINTS, 0, count);
      gl.enable(gl.BLEND);
      gl.depthMask(false);
    } else {
      // 3. The cloud as additive points, tested against the surface
      //    without adding to the depth buffer.
      gl.depthMask(false);
      setPoints(1, { u_occlusion: 0 });
      gl.drawArrays(gl.POINTS, 0, count);
    }
    // Composite the departing grains before taking a single glow pass.
    if (frame.departing) return this.paintRecap(frame.departing, grainMax, true);
    // The glow is of the cloud alone, so its picture is taken now, before
    // the title is drawn.
    const glowing = frame.glow[0] > 0 || frame.glow[1] > 0;
    if (glowing) this.takeGlow();

    // The shafts of the rays in the air, added behind the title.
    if (frame.shafts[0] > 0) {
      this.takeShafts(frame);
      gl.disable(gl.DEPTH_TEST);
      gl.blendFunc(gl.ONE, gl.ONE);
      gl.useProgram(this.glow.program);
      setUniforms(gl, this.glow, { u_glow: [1, 0], u_film: 0 });
      gl.bindTexture(gl.TEXTURE_2D, this.shafts.texture);
      gl.activeTexture(gl.TEXTURE0 + UNITS.u_wide);
      gl.bindTexture(gl.TEXTURE_2D, this.blank);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindVertexArray(this.quad);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      gl.enable(gl.DEPTH_TEST);
    }

    // 4. The title, over it: behind the grains in front of it, or as far
    //    as the veil lets it through.
    if (title) {
      const t = this.titles.uniforms;
      gl.useProgram(this.titles.program);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      setUniforms(gl, this.titles, {
        u_viewProj: frame.camera.matrix,
        u_center: title.center,
        u_half: title.half,
        u_resolution: [this.width, height],
        u_color: TITLE_COLOR,
        u_fade: title.fade,
        u_cut: 0,
      });
      gl.bindTexture(gl.TEXTURE_2D, title.texture);
      gl.activeTexture(gl.TEXTURE0 + UNITS.u_mask);
      gl.bindTexture(gl.TEXTURE_2D, solid ? this.blank : this.mask.texture);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindVertexArray(this.quad);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      if (discs > 0) {
        // The letters go into the depth buffer as well, so that a disc
        // behind them stays behind them.
        gl.colorMask(false, false, false, false);
        gl.depthMask(true);
        gl.uniform1f(t.u_cut, 1);
        gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
        gl.colorMask(true, true, true, true);
        gl.depthMask(false);
      }
    }

    // 5. Add the glow and apply film grain in the same pass.
    if (glowing) this.addGlow(frame);

    // 6. The grains out of focus: discs that let through part of what is
    //    behind them, tested against the depth buffer without adding to it.
    if (discs > 0) {
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      setGrains(this.discs);
      gl.bindVertexArray(vaos[this.current].discs);
      gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, discs);
    }
    gl.bindVertexArray(null);
    gl.depthMask(true);
    gl.disable(gl.DEPTH_TEST);
  }

  // The miniatures share one projection pass and the world's glow.
  paintRecap(frame, grainMax, overLogos = false) {
    const gl = this.gl;
    if (overLogos) {
      gl.depthMask(true);
    } else {
      gl.activeTexture(gl.TEXTURE0);
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      gl.viewport(0, 0, this.width, this.height);
      gl.clearColor(0, 0, 0, 1);
      gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
      gl.enable(gl.DEPTH_TEST);
    }
    gl.disable(gl.BLEND);
    gl.useProgram(this.mosaic.program);
    setUniforms(gl, this.mosaic, frame.rest, { u_maxSize: grainMax, u_dpr: this.dpr });
    gl.bindVertexArray(this.pair(this.recap, this.recap)[this.current].points);
    gl.drawArrays(gl.POINTS, 0, this.formation(this.recap).count);
    this.takeGlow();
    this.addGlow(frame);
    gl.bindVertexArray(null);
    gl.disable(gl.DEPTH_TEST);
  }

  paintWave(uniforms) {
    const gl = this.gl;
    gl.viewport(...this.musicBox);
    gl.enable(gl.SCISSOR_TEST);
    gl.scissor(...this.musicBox);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.useProgram(this.wave.program);
    // The button stays the same size even on tall screens.
    setUniforms(gl, this.wave, uniforms, { u_maxSize: 1.5 * this.dpr });
    gl.drawArrays(gl.POINTS, 0, 96);
    gl.disable(gl.SCISSOR_TEST);
    gl.viewport(0, 0, this.width, this.height);
  }

  addGlow(frame) {
    const gl = this.gl;
    gl.disable(gl.DEPTH_TEST);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.useProgram(this.glow.program);
    setUniforms(gl, this.glow, { u_glow: frame.glow, u_film: 9 / 255 });
    gl.bindTexture(gl.TEXTURE_2D, this.halvings[GLOW_NEAR].texture);
    gl.activeTexture(gl.TEXTURE0 + UNITS.u_wide);
    gl.bindTexture(gl.TEXTURE_2D, this.halvings[GLOW_WIDE].texture);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindVertexArray(this.quad);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    gl.enable(gl.DEPTH_TEST);
  }

  // Takes the picture on screen for the glow: halves it again and again,
  // and blurs the two halvings the glow is made of.
  takeGlow() {
    const gl = this.gl;
    let source = { framebuffer: null, width: this.width, height: this.height };
    for (const target of this.halvings) {
      gl.bindFramebuffer(gl.READ_FRAMEBUFFER, source.framebuffer);
      gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, target.framebuffer);
      gl.blitFramebuffer(
        0,
        0,
        source.width,
        source.height,
        0,
        0,
        target.width,
        target.height,
        gl.COLOR_BUFFER_BIT,
        gl.LINEAR,
      );
      source = target;
    }
    gl.disable(gl.BLEND);
    gl.disable(gl.DEPTH_TEST);
    gl.useProgram(this.blur.program);
    gl.bindVertexArray(this.quad);
    for (const [level, scratch] of this.scratch) {
      const target = this.halvings[level];
      // Across into the second picture, then down and back into the first.
      for (const [from, to, step, coded] of [
        [target, scratch, [1 / target.width, 0], 0],
        [scratch, target, [0, 1 / target.height], 1],
      ]) {
        gl.bindFramebuffer(gl.FRAMEBUFFER, to.framebuffer);
        gl.viewport(0, 0, to.width, to.height);
        setUniforms(gl, this.blur, { u_step: step, u_coded: coded });
        gl.bindTexture(gl.TEXTURE_2D, from.texture);
        gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      }
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.width, this.height);
    gl.enable(gl.BLEND);
    gl.enable(gl.DEPTH_TEST);
  }

  // Draws what is solid into the two depth pictures: as the rays see it
  // from where they start, and as the camera does. That is the bodies and
  // the water under a funnel's particles.
  takeShadows(frame) {
    const gl = this.gl;
    const surface = frame.solid > 0 ? this.formation(frame.from).surface : null;
    gl.disable(gl.BLEND);
    gl.enable(gl.DEPTH_TEST);
    gl.depthMask(true);
    for (const [target, view] of [
      [this.shadow, { u_viewProj: frame.rays.matrix, u_eye: frame.rays.eye }],
      [this.sight, {}],
    ]) {
      const lit = target === this.shadow;
      // Only the shafts in the air sample the camera's depth picture.
      if (!lit && frame.shafts[0] === 0) continue;
      gl.bindFramebuffer(gl.FRAMEBUFFER, target.framebuffer);
      gl.viewport(0, 0, target.width, target.height);
      gl.clear(gl.DEPTH_BUFFER_BIT);
      if (surface) {
        // The rays start outside the funnel and come in through its
        // wall, as the sun does through the top of a wave: only the
        // water that faces them from the inside stands in their way.
        if (lit) {
          gl.enable(gl.CULL_FACE);
          gl.cullFace(frame.rays.cull < 0 ? gl.FRONT : gl.BACK);
        }
        gl.useProgram(this.cast.program);
        setUniforms(gl, this.cast, frame.rest, view);
        gl.bindVertexArray(surface.vao);
        if (!lit || frame.rays.cull !== 0) gl.drawElements(gl.TRIANGLES, surface.count, surface.type, 0);
        gl.disable(gl.CULL_FACE);
      }
      gl.useProgram(this.bodies.program);
      [frame.from, frame.to].forEach((stop, which) => {
        const bodies = this.formation(stop).solids;
        if (!bodies || frame.bodies[which] <= 0 || (which === 1 && frame.to === frame.from)) return;
        setUniforms(gl, this.bodies, frame.rest, frame.look, view, {
          u_bodyOf: which,
          u_body: [frame.bodies[which], 0],
        });
        gl.bindVertexArray(bodies.vao);
        gl.drawArrays(gl.TRIANGLES, 0, bodies.count);
      });
    }
    gl.bindVertexArray(null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.width, this.height);
    gl.disable(gl.DEPTH_TEST);
    gl.enable(gl.BLEND);
  }

  // Draws the shafts into their small picture and blurs it.
  takeShafts(frame) {
    const gl = this.gl;
    const scratch = this.scratch.get(GLOW_NEAR);
    gl.disable(gl.BLEND);
    gl.disable(gl.DEPTH_TEST);
    gl.bindVertexArray(this.quad);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this.shafts.framebuffer);
    gl.viewport(0, 0, this.shafts.width, this.shafts.height);
    gl.useProgram(this.beams.program);
    setUniforms(gl, this.beams, frame.rest, frame.look, { u_shaft: frame.shafts });
    gl.bindTexture(gl.TEXTURE_2D, frame.title ? frame.title.texture : this.blank);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    gl.useProgram(this.blur.program);
    for (const [from, to, step] of [
      [this.shafts, scratch, [1 / scratch.width, 0]],
      [scratch, this.shafts, [0, 1 / scratch.height]],
    ]) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, to.framebuffer);
      setUniforms(gl, this.blur, { u_step: step, u_coded: 1 });
      gl.bindTexture(gl.TEXTURE_2D, from.texture);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, this.width, this.height);
    gl.enable(gl.BLEND);
    gl.enable(gl.DEPTH_TEST);
  }

  teardown() {
    [...this.states, ...this.rested].forEach((buffer) => this.gl.deleteBuffer(buffer));
    // Give the context back now; a browser only allows a handful.
    this.gl.getExtension("WEBGL_lose_context")?.loseContext();
  }
}

// Returns nothing where WebGL2 is missing.
export function createWorld(el, canvas) {
  const gl = canvas.getContext("webgl2", {
    antialias: false,
    alpha: false,
    powerPreference: "high-performance",
    // With reduced motion, only the music button's viewport gets repainted during playback.
    preserveDrawingBuffer: Boolean(el.querySelector('[data-part="music"]').dataset.track),
  });
  return gl ? new GLWorld(el, canvas, gl) : null;
}
