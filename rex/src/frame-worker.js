// Kitty's graphics protocol takes PNG and serve-sim streams full-size JPEGs, so each frame is
// decoded, scaled to the cells it fills and encoded again, off the drawing thread. The same
// conversion as @tuist/pi-sandbox's viewer, with photon (WebAssembly, no native build).
import { createRequire } from 'node:module';
import { parentPort } from 'node:worker_threads';

const photon = createRequire(import.meta.url)('@silvia-odwyer/photon-node');

parentPort.on('message', request => {
  try {
    parentPort.postMessage(convert(request));
  } catch (error) {
    parentPort.postMessage({ seq: request.seq, error: String(error) });
  }
});

function convert({ seq, jpeg, width, height }) {
  const started = performance.now();
  const source = photon.PhotonImage.new_from_byteslice(jpeg);
  const sourceWidth = source.get_width();
  const sourceHeight = source.get_height();
  // Fit inside width × height, keeping the screen's aspect.
  const scale = Math.min(1, width / sourceWidth, height / sourceHeight);
  const w = Math.max(1, Math.round(sourceWidth * scale));
  const h = Math.max(1, Math.round(sourceHeight * scale));
  const scaled = scale < 1 ? photon.resize(source, w, h, photon.SamplingFilter.Triangle) : source;
  const png = Buffer.from(scaled.get_bytes()).toString('base64');
  if (scaled !== source) scaled.free();
  source.free();
  return { seq, png, width: w, height: h, sourceWidth, sourceHeight, ms: performance.now() - started };
}
