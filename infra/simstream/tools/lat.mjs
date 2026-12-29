// Tap → first changed frame through simstream's WebSocket. Needs a page that flips
// black/white on touchstart. Usage: node lat.mjs <host> <port> <token> <taps>
import WebSocket from 'ws';
// A full-screen black/white flip is a frame larger than `big` bytes (lower it for small sizes).
const [host = '127.0.0.1', port = '3300', token = '', N = '20', big = '8000'] = process.argv.slice(2);
const ws = new WebSocket(`ws://${host}:${port}/`, { headers: { Authorization: `Bearer ${token}` } });
let lastBig = 0, waiting = null, bytes = 0, frames = 0;
const acks = new Map();
ws.on('message', (d, binary) => {
  if (!binary) { const j = JSON.parse(d.toString()); acks.get(j.ack)?.(j); acks.delete(j.ack); return; }
  const b = Buffer.from(d); bytes += b.length;
  if (b[0] === 2 || b[0] === 3) {
    frames++;
    if (b.length > +big) { const now = performance.now(); lastBig = now; if (waiting && now > waiting.t0) { waiting.res(now); waiting = null; } }
  }
});
const sleep = ms => new Promise(r => setTimeout(r, ms));
const pct = (a, p) => { const x = a.filter(v => !isNaN(v)).sort((a, b) => a - b); return x.length ? Math.round(x[Math.min(x.length - 1, Math.floor(x.length * p))]) : null; };
const send = o => ws.send(JSON.stringify(o));
ws.on('open', async () => {
  await sleep(2000);
  const fr = [], ak = [];
  for (let i = 0; i < +N; i++) {
    while (performance.now() - lastBig < 700) await sleep(50);
    await sleep(Math.random() * 100);
    const t0 = performance.now();
    const frame = new Promise(r => { waiting = { t0, res: r }; setTimeout(() => r(NaN), 3000); });
    const ack = new Promise(r => { acks.set(i + 1, j => r(j.ok ? performance.now() : NaN)); setTimeout(() => r(NaN), 3000); });
    send({ t: 'touch', x: 0.5, y: 0.6, p: 0 }); send({ t: 'touch', x: 0.5, y: 0.6, p: 2, id: i + 1 });
    const [tf, ta] = await Promise.all([frame, ack]);
    fr.push(tf - t0); ak.push(ta - t0);
  }
  console.log(JSON.stringify({ host, n: +N, frames, mbytes: +(bytes / 1e6).toFixed(2),
    frame_ms: { min: pct(fr, 0), p50: pct(fr, .5), p90: pct(fr, .9), max: pct(fr, 1), missed: fr.filter(isNaN).length },
    ack_ms: { p50: pct(ak, .5), p90: pct(ak, .9) } }));
  process.exit(0);
});
ws.on('unexpected-response', (_, r) => { console.error('rejected', r.statusCode); process.exit(1); });
ws.on('error', e => { console.error('ws error', e.message); process.exit(1); });
