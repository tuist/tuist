import { createRequire } from 'node:module';
import { parentPort } from 'node:worker_threads';

// Kitty's graphics protocol takes PNG, and serve-sim streams full-size JPEGs, so each frame is
// decoded, scaled to the cells it fills and encoded again, off the TUI's thread. Photon is the
// WebAssembly image library Pi itself converts images with.
const photon = createRequire(import.meta.url)('@silvia-odwyer/photon-node') as typeof import('@silvia-odwyer/photon-node');

export type FrameRequest = { seq: number; jpeg: Uint8Array; width: number; height: number };
export type FrameResult =
  | { seq: number; png: string; width: number; height: number; sourceWidth: number; sourceHeight: number; ms: number }
  // A frame that did not decode; the worker stays usable.
  | { seq: number; error: string };

parentPort!.on('message', (request: FrameRequest) => {
  try {
    parentPort!.postMessage(convert(request));
  } catch (error) {
    parentPort!.postMessage({ seq: request.seq, error: String(error) } satisfies FrameResult);
  }
});

function convert({ seq, jpeg, width, height }: FrameRequest): FrameResult {
  const started = performance.now();
  const source = photon.PhotonImage.new_from_byteslice(jpeg);
  const sourceWidth = source.get_width();
  const sourceHeight = source.get_height();
  // SamplingFilter.Triangle: bilinear, sharp enough for text at a third of the size.
  const scaled = width < sourceWidth ? photon.resize(source, width, height, photon.SamplingFilter.Triangle) : source;
  const png = Buffer.from(scaled.get_bytes()).toString('base64');
  if (scaled !== source) scaled.free();
  source.free();
  return {
    seq,
    png,
    width: scaled === source ? sourceWidth : width,
    height: scaled === source ? sourceHeight : height,
    sourceWidth,
    sourceHeight,
    ms: performance.now() - started,
  };
}
