/*
 * Tuist Wrapped: laying a formation out, on the page's thread or off it.
 *
 * A formation is up to a million points, a few pictures and a few meshes,
 * worked out by the generators in scenes.js. That takes a fast machine a
 * few hundred milliseconds and an old phone seconds, and a page that does
 * it on its own thread stands still for as long. So the stage asks a worker
 * for its formations (see Layouts) and lays one out itself only where
 * there is no worker to ask.
 *
 * The worker is this same file: a module worker started from the chunk
 * this code is bundled into, which finds itself in a worker and answers.
 * It needs no entry point of its own in the build, and it always runs the
 * same generators as the page, so a formation is the same numbers wherever
 * it was laid out.
 */

import { GENERATORS, SOLIDS, SURFACES, SURFACE_STRIDE, WALLS } from "./scenes.js";

// A formation is told from every other by what it is laid out from.
const keyOf = (chain, last, count) => JSON.stringify([count, chain.slice(0, last + 1)]);

// The points of the place `last` of a chain (see layOut).
function pointsOf(chain, count, kept, last) {
  if (kept.key === keyOf(chain, last, count)) return kept.points;
  const { generator, params } = chain[last];
  const origin = last > 0 ? pointsOf(chain, count, kept, last - 1) : null;
  return GENERATORS[generator](params, count, origin);
}

/*
 * A mesh given as loose triangles, with every corner written out, as one
 * list of the corners that differ and the triangles as numbers into it.
 * The triangles are the same ones in the same order; a corner that six of
 * them share is worked out by the vertex shader once, not six times.
 */
export function indexed(triangles, stride) {
  const bits = new Uint32Array(triangles.buffer, triangles.byteOffset, triangles.length);
  const corners = triangles.length / stride;
  const seen = new Map();
  const indices = new Uint32Array(corners);
  const vertices = new Float32Array(triangles.length);
  let count = 0;
  for (let corner = 0; corner < corners; corner++) {
    let key = "";
    for (let i = 0; i < stride; i++) key += `${bits[corner * stride + i]},`;
    let index = seen.get(key);
    if (index === undefined) {
      index = count++;
      seen.set(key, index);
      for (let i = 0; i < stride; i++) vertices[index * stride + i] = triangles[corner * stride + i];
    }
    indices[corner] = index;
  }
  return {
    vertices: vertices.slice(0, count * stride),
    indices: count <= 65536 ? Uint16Array.from(indices) : indices,
  };
}

/*
 * Everything a formation is made of: its points; the solid surface under
 * them, the pictures of its foam and its ridges and its small waves, where
 * it is a funnel; and its solid bodies, where it has them.
 *
 * `chain` is the place's generator and parameters, after those of the
 * places it is laid out after, the first of them first: a place laid out
 * after another is given that one's points. `kept` holds the points of one
 * formation between calls, so they need not be worked out twice: it is
 * filled when `keep` says another place is laid out after this one.
 */
export function layOut(chain, count, kept, keep) {
  const last = chain.length - 1;
  const points = pointsOf(chain, count, kept, last);
  if (keep) Object.assign(kept, { key: keyOf(chain, last, count), points });
  const { generator, params } = chain[last];
  const wall = WALLS[generator]?.(params, count) ?? null;
  const surface = SURFACES[generator]?.(params) ?? null;
  return {
    points,
    surface: surface && indexed(surface, SURFACE_STRIDE),
    foam: wall?.foam ?? null,
    relief: wall?.relief ?? null,
    chop: wall?.chop ?? null,
    solids: SOLIDS[generator]?.(params) ?? null,
  };
}

// The worker's side. What it keeps, it keeps a copy of: the points it
// answers with leave it for the page.
const scope = typeof WorkerGlobalScope !== "undefined" && self instanceof WorkerGlobalScope ? self : null;
if (scope) {
  const kept = { key: null, points: null };
  scope.onmessage = ({ data: { id, chain, count, keep } }) => {
    const parts = layOut(chain, count, kept, keep);
    if (kept.points === parts.points) kept.points = parts.points.slice();
    const buffers = [parts.points, parts.surface?.vertices, parts.surface?.indices, parts.foam?.texels];
    scope.postMessage(
      { id, parts },
      [...buffers, parts.relief?.texels, parts.chop, parts.solids].filter(Boolean).map((array) => array.buffer),
    );
  };
}

/*
 * The page's side: a worker to ask for formations. `request` hands a job
 * (the arguments of layOut) to it and calls `done` with what it made,
 * unless the request is cancelled first. `onFail` is called once if the
 * worker cannot be had, which is the case in a browser without module
 * workers: the page then lays its formations out itself.
 */
export class Layouts {
  constructor(onFail) {
    this.jobs = new Map();
    this.next = 1;
    this.worker = new Worker(import.meta.url, { type: "module" });
    this.worker.onmessage = ({ data: { id, parts } }) => {
      const done = this.jobs.get(id);
      this.jobs.delete(id);
      done?.(parts);
    };
    this.worker.onerror = (event) => {
      event.preventDefault();
      onFail();
    };
  }

  request(job, done) {
    const id = this.next++;
    this.jobs.set(id, done);
    this.worker.postMessage({ id, ...job });
    return id;
  }

  cancel(id) {
    this.jobs.delete(id);
  }

  close() {
    this.jobs.clear();
    this.worker.terminate();
  }
}
