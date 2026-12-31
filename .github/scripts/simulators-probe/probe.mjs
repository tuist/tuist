// Cloud simulators end-to-end probe, one platform per run: creates an iOS
// simulator or an Android emulator through the public API, installs and
// launches the newest Preview that runs on it, taps through the device tools,
// opens the live view and waits for H.264 frames and a touch ack, records a
// few seconds of video, and deletes the simulator. Each failure names the step
// that broke, as the annotation title and in the job summary, so a red run
// reads as "iOS live view" without opening the log.
//
// Env: TUIST_URL, ACCOUNT, PLATFORM (ios or android), PREVIEW_PROJECT
// (account/project whose previews to install), and optionally
// CREATE_TIMEOUT_SECONDS (default 600) and RESULT_FILE (JSON of the steps).
// In GitHub Actions it signs in with the job's identity token (`id-token:
// write`). To run it elsewhere, pass TUIST_TOKEN with account:sandboxes:write
// and project:previews:read.
import { appendFileSync, writeFileSync } from "node:fs";

const env = (name, fallback) => {
  const value = process.env[name] ?? fallback;
  if (value === undefined || value === "") throw new Error(`${name} is not set`);
  return value;
};

const server = env("TUIST_URL").replace(/\/$/, "");
let token = process.env.TUIST_TOKEN;
const account = env("ACCOUNT");
const platform = env("PLATFORM");
const previewProject = env("PREVIEW_PROJECT");
const device = process.env.DEVICE || undefined;
const createTimeout = Number(env("CREATE_TIMEOUT_SECONDS", "600")) * 1000;
const label = platform === "android" ? "Android" : "iOS";
const base = `${server}/api/accounts/${account}/sandboxes/simulators`;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const steps = [];
let current = null;
let simulator = null;
let deleted = false;

class StepError extends Error {
  constructor(message, code) {
    super(message);
    this.code = code;
  }
}

async function step(name, fn) {
  current = name;
  const started = Date.now();
  const detail = await fn();
  const seconds = (Date.now() - started) / 1000;
  steps.push({ step: name, seconds, ...(detail ?? {}) });
  console.log(`ok   ${label} ${name} (${seconds.toFixed(1)} s)${detail?.note ? `: ${detail.note}` : ""}`);
  return detail;
}

// Calls the API and returns the parsed body; anything but the expected status
// fails the step with the server's `code` and `message`.
async function api(method, path, { body, expect = [200], timeoutMs = 120_000 } = {}) {
  const response = await fetch(path.startsWith("http") ? path : `${base}${path}`, {
    method,
    headers: {
      Authorization: `Bearer ${token}`,
      Accept: "application/json",
      ...(body ? { "Content-Type": "application/json" } : {}),
    },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(timeoutMs),
  });
  const text = await response.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    // A proxy's error page: report the status below.
  }
  if (!expect.includes(response.status)) {
    const reason = json?.code ? `${json.code}: ${json.message}` : text.slice(0, 300);
    const shown = path.startsWith("http") ? new URL(path).pathname : `.../simulators${path}`;
    throw new StepError(`${method} ${shown} answered ${response.status} (${reason})`, json?.code);
  }
  return json;
}

// Trades the job's GitHub identity token for a Tuist token that lasts an hour,
// as `tuist auth login` does in CI. The server grants sandbox access only to
// simulators-probe.yml on main (TuistWeb.API.OIDCController).
async function signIn() {
  const request = await fetch(`${env("ACTIONS_ID_TOKEN_REQUEST_URL")}&audience=tuist`, {
    headers: { Authorization: `Bearer ${env("ACTIONS_ID_TOKEN_REQUEST_TOKEN")}` },
    signal: AbortSignal.timeout(30_000),
  });
  if (!request.ok) throw new StepError(`GitHub answered ${request.status} to the identity token request`);
  const { value } = await request.json();
  const response = await fetch(`${server}/api/auth/oidc/token`, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json" },
    body: JSON.stringify({ token: value }),
    signal: AbortSignal.timeout(30_000),
  });
  if (!response.ok) {
    throw new StepError(`the token exchange answered ${response.status} (${(await response.text()).slice(0, 300)})`);
  }
  token = (await response.json()).access_token;
}

async function findSimulator(id) {
  const { simulators } = await api("GET", "");
  return simulators.find((s) => s.id === id) ?? null;
}

// The newest Preview of the project that runs on this platform.
async function newestPreview() {
  const [owner, project] = previewProject.split("/");
  const supported = platform === "android" ? "android" : "ios_simulator";
  const query = new URLSearchParams({ page_size: "1", "supported_platforms[]": supported });
  const { previews } = await api("GET", `${server}/api/projects/${owner}/${project}/previews?${query}`);
  if (!previews?.length) throw new StepError(`${previewProject} has no Preview that runs on ${label}`);
  return previews[0];
}

// Opens the view's WebSocket and resolves once simstream (or emuview) sent the
// avcC record and a key frame, then a touch's ack. Frames count from both.
function watchView(view) {
  return new Promise((resolve, reject) => {
    const socket = new WebSocket(view.websocket_url, {
      protocols: [`token.${view.stream_token}`],
      headers: { "X-Tuist-Port-Token": view.access_token },
    });
    socket.binaryType = "arraybuffer";
    const started = Date.now();
    const counts = { avcc: 0, key: 0, delta: 0, bytes: 0 };
    let firstKeyMs = null;
    let touchSent = false;
    const timer = setTimeout(
      () => finish(new StepError(`no ${counts.key ? "touch ack" : "key frame"} within 60 s (${JSON.stringify(counts)})`)),
      60_000,
    );
    const finish = (error, value) => {
      clearTimeout(timer);
      socket.close();
      error ? reject(error) : resolve(value);
    };
    const touch = () => {
      touchSent = true;
      // Below the status bar and above the home indicator, as a viewer's click.
      socket.send(JSON.stringify({ t: "touch", x: 0.5, y: 0.5, p: 0 }));
      socket.send(JSON.stringify({ t: "touch", x: 0.5, y: 0.5, p: 2, id: 1 }));
    };
    socket.addEventListener("message", ({ data }) => {
      if (typeof data === "string") {
        const message = JSON.parse(data);
        if (message.ack !== 1) return;
        if (!message.ok) return finish(new StepError(`the touch was refused: ${message.error ?? "no reason"}`));
        return finish(null, { first_key_frame_seconds: firstKeyMs / 1000, ...counts });
      }
      const bytes = new Uint8Array(data);
      counts.bytes += bytes.length;
      if (bytes[0] === 1) counts.avcc++;
      else if (bytes[0] === 2 || bytes[0] === 4) counts.key++;
      else if (bytes[0] === 3 || bytes[0] === 5) counts.delta++;
      if (counts.avcc && counts.key && !touchSent) {
        firstKeyMs = Date.now() - started;
        touch();
      }
    });
    socket.addEventListener("error", (event) =>
      finish(new StepError(`the WebSocket failed: ${event.message ?? event.error?.message ?? "no reason"}`)),
    );
    socket.addEventListener("close", ({ code, reason }) =>
      finish(new StepError(`the WebSocket closed (${code}${reason ? ` ${reason}` : ""}) after ${JSON.stringify(counts)}`)),
    );
  });
}

// The recording runs `recordingWaitMs` between the start's answer and the
// stop. A Mac's recorder starts after the answer, so 7 s of it held 6.24 s
// (2026-12-23); half the wait leaves room for that and still fails a file
// that ends at the screen's last change, as simctl's did (0.067 s).
const recordingWaitMs = 4_000;
const minRecordingSeconds = recordingWaitMs / 1000 / 2;

// When the video track's last frame starts, in seconds, or null without a
// video track. A player stops after the last frame, whatever the file's
// duration says, so this is how long the recording plays.
function lastFrameSeconds(mp4) {
  const view = new DataView(mp4.buffer, mp4.byteOffset, mp4.byteLength);
  const type = (at) => String.fromCharCode(...mp4.subarray(at, at + 4));
  const boxes = (start, end) => {
    const found = [];
    for (let at = start; at + 8 <= end; ) {
      let size = view.getUint32(at);
      let header = 8;
      if (size === 1) [size, header] = [Number(view.getBigUint64(at + 8)), 16];
      else if (size === 0) size = end - at;
      if (size < header || at + size > end) break;
      found.push({ type: type(at + 4), body: at + header, end: at + size });
      at += size;
    }
    return found;
  };
  const child = (box, name) => box && boxes(box.body, box.end).find((b) => b.type === name);
  const moov = boxes(0, mp4.byteLength).find((b) => b.type === "moov");
  for (const trak of moov ? boxes(moov.body, moov.end).filter((b) => b.type === "trak") : []) {
    const mdia = child(trak, "mdia");
    const hdlr = child(mdia, "hdlr");
    if (!hdlr || type(hdlr.body + 8) !== "vide") continue;
    const mdhd = child(mdia, "mdhd");
    const stts = child(child(child(mdia, "minf"), "stbl"), "stts");
    if (!mdhd || !stts) return null;
    const timescale = view.getUint32(mdhd.body + (view.getUint8(mdhd.body) === 1 ? 20 : 12));
    let decoded = 0;
    let last = 0;
    for (let i = 0, count = view.getUint32(stts.body + 4); i < count; i++) {
      const at = stts.body + 8 + 8 * i;
      decoded += view.getUint32(at) * view.getUint32(at + 4);
      last = view.getUint32(at + 4);
    }
    return (decoded - last) / timescale;
  }
  return null;
}

// A failed run deletes what it made. A simulator still `creating` can't be
// deleted, so wait for its create to end first; the reaper takes it after 5
// minutes otherwise.
async function cleanUp() {
  if (!simulator || deleted) return;
  const deadline = Date.now() + 6 * 60_000;
  while (Date.now() < deadline) {
    try {
      const found = await findSimulator(simulator.id);
      if (!found) return;
      if (found.state !== "creating") {
        await api("DELETE", `/${simulator.id}`, { expect: [204, 404] });
        console.log(`cleanup: deleted ${label} simulator ${simulator.id}`);
        return;
      }
    } catch (error) {
      console.log(`cleanup: ${error.message}`);
    }
    await sleep(10_000);
  }
  console.log(`::warning title=${label} cleanup::simulator ${simulator.id} is left for the reaper`);
}

async function main() {
  if (!token) await step("sign in", signIn);

  const preview = await step("preview lookup", async () => {
    const preview = await newestPreview();
    return { preview_id: preview.id, app_id: preview.bundle_identifier, note: `${preview.bundle_identifier} ${preview.id}` };
  });

  // A full fleet (`fleet_busy`, answered or as a failed create) is retried
  // every 30 s, as `tuist simulator create --wait-timeout` does, and fails as
  // the step `capacity` once the create timeout ran out. Anything else fails
  // the create at once.
  await step("create", async () => {
    const deadline = Date.now() + createTimeout;
    let attempts = 0;
    let busy = null;
    while (true) {
      if (Date.now() > deadline) {
        current = "capacity";
        throw new StepError(`no room after ${attempts} attempts in ${createTimeout / 1000} s: ${busy}`, "fleet_busy");
      }
      attempts++;
      const attemptStarted = Date.now();
      try {
        simulator = await api("POST", "", { body: { platform, device, wait_seconds: 60 }, expect: [201], timeoutMs: 180_000 });
      } catch (error) {
        // `account_busy`: another create on the account (the other platform's
        // job) held the account lock; it clears in seconds.
        if (error.code === "account_busy") {
          await sleep(5_000);
          continue;
        }
        if (error.code !== "fleet_busy") throw error;
        busy = error.message;
        await sleep(Math.max(0, 30_000 - (Date.now() - attemptStarted)));
        continue;
      }
      while (simulator.state === "creating" && Date.now() < deadline) {
        await sleep(5_000);
        simulator = (await findSimulator(simulator.id)) ?? { ...simulator, state: "gone" };
      }
      if (simulator.state === "ready") break;
      if (simulator.state === "creating") throw new StepError(`still creating after ${createTimeout / 1000} s`);
      if (simulator.error_code !== "fleet_busy") {
        throw new StepError(`ended ${simulator.state}: ${simulator.error_code ?? ""} ${simulator.error_message ?? ""}`.trim());
      }
      busy = simulator.error_message;
      simulator = null;
      await sleep(Math.max(0, 30_000 - (Date.now() - attemptStarted)));
    }
    return {
      simulator_id: simulator.id,
      device: simulator.device_type,
      runtime: simulator.runtime,
      attempts,
      note: `${simulator.id} after ${attempts} attempt(s)`,
    };
  });

  await step("install preview", async () => {
    const installed = await api("POST", `/${simulator.id}/install`, {
      body: { preview_id: preview.preview_id },
      timeoutMs: 300_000,
    });
    if (installed?.app_id !== preview.app_id) throw new StepError(`installed ${installed?.app_id}, not ${preview.app_id}`);
  });

  await step("launch", async () => {
    await api("POST", `/${simulator.id}/launch`, { body: { app_id: preview.app_id } });
  });

  await step("tap", async () => {
    // The center of the screen, in the tree's points (iOS) or pixels (Android).
    // Launch returns once the app's process starts, which can be before its
    // first window is in the tree, so wait up to 10 s for a root frame.
    const deadline = Date.now() + 10_000;
    let frame;
    while (true) {
      const ui = await api("GET", `/${simulator.id}/ui`);
      frame = ui?.elements?.[0]?.frame;
      if (frame?.width) break;
      if (Date.now() > deadline) throw new StepError("the accessibility tree has no root element with a frame");
      await sleep(1_000);
    }
    const body = {
      input: "tap",
      x: Math.round(frame.x + frame.width / 2),
      y: Math.round(frame.y + frame.height / 2),
      then_describe: true,
    };
    const result = await api("POST", `/${simulator.id}/input`, { body });
    if (!result?.screen) throw new StepError("the tap answered without the screen it left");
  });

  await step("live view", async () => {
    const view = await api("POST", `/${simulator.id}/view`, { timeoutMs: 180_000 });
    return watchView(view);
  });

  await step("recording", async () => {
    const started = await api("POST", `/${simulator.id}/recording`);
    if (!started?.recording) throw new StepError("the start answered recording: false");
    await sleep(recordingWaitMs);
    const recorded = await api("DELETE", `/${simulator.id}/recording`, { timeoutMs: 180_000 });
    if (!(recorded?.size_bytes > 0)) throw new StepError(`the recording is ${recorded?.size_bytes} bytes`);
    const download = await fetch(recorded.url, { signal: AbortSignal.timeout(60_000) });
    const mp4 = new Uint8Array(await download.arrayBuffer());
    // An MP4 opens with its `ftyp` box at offset 4.
    if (!download.ok || new TextDecoder().decode(mp4.slice(4, 8)) !== "ftyp") {
      throw new StepError(`the download answered ${download.status} without an MP4 header`);
    }
    const seconds = lastFrameSeconds(mp4);
    if (seconds === null) throw new StepError("the recording has no video track");
    if (seconds < minRecordingSeconds) {
      throw new StepError(
        `the recording's last frame starts at ${seconds.toFixed(2)} s of the ${recordingWaitMs / 1000} s it recorded`,
      );
    }
    return { size_bytes: recorded.size_bytes, last_frame_seconds: Number(seconds.toFixed(2)) };
  });

  await step("delete", async () => {
    await api("DELETE", `/${simulator.id}`, { expect: [204] });
    deleted = true;
    if (await findSimulator(simulator.id)) throw new StepError("the simulator is still listed after its delete");
  });
}

let failure = null;
try {
  await main();
} catch (error) {
  failure = error;
  const title = `${label} ${current ?? "setup"}`;
  const message = error instanceof StepError ? error.message : `${error.name}: ${error.message}`;
  console.log(`::error title=${title}::${message}`);
  if (process.env.GITHUB_STEP_SUMMARY) {
    appendFileSync(process.env.GITHUB_STEP_SUMMARY, `### ${title} failed\n\n${message}\n\n`);
  }
} finally {
  await cleanUp();
}

if (process.env.GITHUB_STEP_SUMMARY) {
  const rows = steps.map((s) => `| ${label} ${s.step} | ${s.seconds.toFixed(1)} s |`).join("\n");
  appendFileSync(process.env.GITHUB_STEP_SUMMARY, `| Step | Time |\n| --- | --- |\n${rows}\n\n`);
}
if (process.env.RESULT_FILE) {
  writeFileSync(
    process.env.RESULT_FILE,
    JSON.stringify({ platform, ok: !failure, failed_step: failure ? current : null, steps }, null, 2),
  );
}
process.exit(failure ? 1 : 0);
