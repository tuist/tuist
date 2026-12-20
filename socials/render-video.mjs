#!/usr/bin/env node
// Renders a frame-driven HTML animation card under socials/cards/ to an H.264 MP4
// video using headless Chrome DevTools Protocol + ffmpeg. Zero npm dependencies.
//
// The HTML page must expose `window.renderFrame(seconds)`.
//
// Usage:
//   node socials/render-video.mjs <card.html> [--duration 8.0] [--fps 30] [--width 1200] [--height 675] [--scale 1.6]
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const root = dirname(fileURLToPath(import.meta.url));
const outDir = join(root, "out");

function findChrome() {
  const candidates = [
    process.env.CHROME,
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "/usr/bin/google-chrome",
    "/usr/bin/chromium",
    "/usr/bin/chromium-browser",
  ];
  const agentBrowser = join(homedir(), ".agent-browser", "browsers");
  if (existsSync(agentBrowser)) {
    for (const dir of readdirSync(agentBrowser).sort().reverse()) {
      candidates.push(join(agentBrowser, dir, "chrome"));
    }
  }
  const found = candidates.find((p) => p && existsSync(p));
  if (!found) {
    console.error("Chrome not found. Set CHROME=/path/to/chrome.");
    process.exit(1);
  }
  return found;
}

const args = process.argv.slice(2);
function popFlag(name, fallback) {
  const idx = args.indexOf(name);
  if (idx >= 0) {
    return args.splice(idx, 2)[1];
  }
  return fallback;
}

const duration = Number(popFlag("--duration", "8.0"));
const fps = Number(popFlag("--fps", "30"));
const width = Number(popFlag("--width", "1200"));
const height = Number(popFlag("--height", "675"));
const scale = Number(popFlag("--scale", "1.6")); // 1200x675 * 1.6 = 1920x1080

if (args.length !== 1) {
  console.error("Usage: node socials/render-video.mjs <card.html> [--duration 8.0] [--fps 30]");
  process.exit(1);
}

const cardPath = resolve(args[0]);
const url = pathToFileURL(cardPath).href;
const chrome = findChrome();
mkdirSync(outDir, { recursive: true });
const outMp4 = join(outDir, `${basename(cardPath, ".html")}.mp4`);
const userDataDir = mkdtempSync(join(tmpdir(), "socials-video-"));

const chromeProc = spawn(
  chrome,
  [
    "--headless=new",
    "--no-sandbox",
    "--disable-gpu",
    "--hide-scrollbars",
    "--allow-file-access-from-files",
    "--remote-debugging-port=0",
    `--user-data-dir=${userDataDir}`,
    `--window-size=${width},${height}`,
    "about:blank",
  ],
  { stdio: ["ignore", "pipe", "pipe"] }
);

let wsEndpoint = null;
await new Promise((resolveReady, rejectReady) => {
  let stderr = "";
  const timer = setTimeout(() => rejectReady(new Error("Timed out waiting for Chrome DevTools")), 15000);
  chromeProc.stderr.on("data", (chunk) => {
    stderr += chunk.toString();
    const match = stderr.match(/DevTools listening on (ws:\/\/[^\s]+)/);
    if (match) {
      wsEndpoint = match[1];
      clearTimeout(timer);
      resolveReady();
    }
  });
  chromeProc.on("exit", (code) => {
    clearTimeout(timer);
    rejectReady(new Error(`Chrome exited early (${code}): ${stderr}`));
  });
});

// Connect to the first page target
const port = new URL(wsEndpoint).port;
const targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
const pageTarget = targets.find((t) => t.type === "page");
const ws = new WebSocket(pageTarget.webSocketDebuggerUrl);

await new Promise((res, rej) => {
  ws.addEventListener("open", res);
  ws.addEventListener("error", rej);
});

let nextId = 1;
const pending = new Map();
ws.addEventListener("message", (event) => {
  const msg = JSON.parse(event.data);
  if (msg.id && pending.has(msg.id)) {
    const { resolve: r, reject: j } = pending.get(msg.id);
    pending.delete(msg.id);
    if (msg.error) j(new Error(msg.error.message));
    else r(msg.result);
  }
});

function send(method, params = {}) {
  const id = nextId++;
  return new Promise((r, j) => {
    pending.set(id, { resolve: r, reject: j });
    ws.send(JSON.stringify({ id, method, params }));
  });
}

try {
  await send("Page.enable");
  await send("Emulation.setDeviceMetricsOverride", {
    width,
    height,
    deviceScaleFactor: scale,
    mobile: false,
  });
  await send("Page.navigate", { url });
  // Wait for fonts and SVG/images to settle
  await new Promise((r) => setTimeout(r, 1200));
  await send("Runtime.evaluate", {
    expression: "document.fonts.ready",
    awaitPromise: true,
  });

  const totalFrames = Math.round(duration * fps);
  const ffmpeg = spawn(
    "ffmpeg",
    [
      "-y",
      "-f", "image2pipe",
      "-vcodec", "png",
      "-r", String(fps),
      "-i", "-",
      "-c:v", "libx264",
      "-preset", "slow",
      "-crf", "16",
      "-pix_fmt", "yuv420p",
      "-movflags", "+faststart",
      outMp4,
    ],
    { stdio: ["pipe", "ignore", "pipe"] }
  );

  let ffErr = "";
  ffmpeg.stderr.on("data", (d) => (ffErr += d.toString()));

  for (let i = 0; i < totalFrames; i++) {
    const t = i / fps;
    await send("Runtime.evaluate", {
      expression: `window.renderFrame(${t.toFixed(6)})`,
    });
    const { data } = await send("Page.captureScreenshot", { format: "png" });
    const buf = Buffer.from(data, "base64");
    if (!ffmpeg.stdin.write(buf)) {
      await new Promise((r) => ffmpeg.stdin.once("drain", r));
    }
  }
  ffmpeg.stdin.end();

  await new Promise((res, rej) => {
    ffmpeg.on("close", (code) => {
      if (code === 0) res();
      else rej(new Error(`ffmpeg exited ${code}:\n${ffErr}`));
    });
  });

  console.log(`${outMp4} (${Math.round(width * scale)}x${Math.round(height * scale)}, ${duration}s @ ${fps}fps)`);
} finally {
  ws.close();
  chromeProc.kill();
  rmSync(userDataDir, { recursive: true, force: true });
}
