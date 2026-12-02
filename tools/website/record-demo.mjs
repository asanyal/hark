// Records demo/hero.html (the animated desktop mockup) into assets/hark-demo.mp4.
//
//   1. Serve the website folder:  python3 tools/website/serve.py
//   2. Run:                       node tools/website/record-demo.mjs
//
// Needs Node 22+ (built-in WebSocket), Google Chrome, and Swift (Xcode command line tools).
// Chrome renders the mockup frame by frame with its clock under our control, so the
// result is smooth and identical every run; encode.swift (next to this file) turns the
// frames into an H.264 MP4 with AVFoundation.

import { spawn, execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const site = path.resolve(here, '../../website');
const URL_ = process.env.DEMO_URL || 'http://localhost:4173/demo/hero.html';
const CHROME = process.env.CHROME || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
const FPS = 30;
const TICKS = 440;            // one full loop of the demo (60 ms per tick), see app.js
const SCALE = 1.2;            // 1200×750 CSS px → 1440×900 video
const POSTER_TICK = 72;       // transcript typed, assistant picker open
const PORT = 9333;

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'hark-demo-'));
const frames = path.join(work, 'frames');
fs.mkdirSync(frames);

const chrome = spawn(CHROME, [
  '--headless=new', `--remote-debugging-port=${PORT}`, `--user-data-dir=${path.join(work, 'profile')}`,
  '--hide-scrollbars', '--mute-audio', '--no-first-run', '--no-default-browser-check',
  '--window-size=1500,900', 'about:blank',
], { stdio: 'ignore' });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function target() {
  for (let i = 0; i < 50; i++) {
    try {
      const list = await (await fetch(`http://127.0.0.1:${PORT}/json/list`)).json();
      const page = list.find((t) => t.type === 'page');
      if (page) return page.webSocketDebuggerUrl;
    } catch { /* Chrome still starting */ }
    await sleep(200);
  }
  throw new Error('Chrome did not start');
}

const ws = new WebSocket(await target());
await new Promise((r) => ws.addEventListener('open', r, { once: true }));
let nextId = 0;
const pending = new Map();
const waiters = [];
ws.addEventListener('message', (e) => {
  const msg = JSON.parse(e.data);
  if (msg.id && pending.has(msg.id)) {
    const { resolve, reject } = pending.get(msg.id);
    pending.delete(msg.id);
    msg.error ? reject(new Error(msg.error.message)) : resolve(msg.result);
  } else if (msg.method) {
    if (msg.method === 'Inspector.targetCrashed') console.error('\nChrome: the page crashed');
    for (const w of [...waiters]) if (w.method === msg.method) { waiters.splice(waiters.indexOf(w), 1); w.resolve(msg.params); }
  }
});
const send = (method, params = {}, timeoutMs = 20000) => new Promise((resolve, reject) => {
  const id = ++nextId;
  const timer = setTimeout(() => { pending.delete(id); reject(new Error(`${method} timed out`)); }, timeoutMs);
  pending.set(id, {
    resolve: (v) => { clearTimeout(timer); resolve(v); },
    reject: (e) => { clearTimeout(timer); reject(e); },
  });
  ws.send(JSON.stringify({ id, method, params }));
});
// Screenshots can stall when Chrome has no fresh frame to hand over; nudge it and retry.
async function capture(clip) {
  for (let attempt = 1; ; attempt++) {
    try {
      return await send('Page.captureScreenshot', { format: 'png', clip, captureBeyondViewport: true }, 8000);
    } catch (e) {
      if (attempt >= 4) throw e;
      await evaluate('document.documentElement.style.setProperty("--nudge", String(Math.random()))');
    }
  }
}
const once = (method) => new Promise((resolve) => waiters.push({ method, resolve }));
const evaluate = async (expression) => {
  const r = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description || 'evaluate failed');
  return r.result.value;
};

// Before the page's scripts run: take over the demo's 60 ms timer, so ticks happen only
// when we say, and expose __frame(dt) to advance ticks plus every CSS animation by dt ms.
const driver = `(() => {
  const realSetInterval = window.setInterval;
  const realClearInterval = window.clearInterval;
  const ticks = new Map(); // our ids are negative, so they never collide with Chrome's
  let nextId = 1;
  window.setInterval = function (fn, ms) {
    if (ms === 60) { const id = -(nextId++); ticks.set(id, fn); return id; }
    return realSetInterval.apply(this, arguments);
  };
  window.clearInterval = function (id) {
    if (ticks.delete(id)) return;
    return realClearInterval.apply(this, arguments);
  };
  let elapsed = 0, done = 0;
  window.__frame = (dt) => {
    elapsed += dt;
    const due = Math.floor(elapsed / 60 + 1e-6);
    while (done < due) { ticks.forEach((f) => f()); done++; }
    for (const a of document.getAnimations()) {
      a.pause();
      a.currentTime = (a.currentTime || 0) + dt;
    }
    return { done, timers: ticks.size };
  };
})();`;

try {
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Inspector.enable');
  await send('Emulation.setDeviceMetricsOverride', { width: 1500, height: 900, deviceScaleFactor: SCALE, mobile: false });
  await send('Page.addScriptToEvaluateOnNewDocument', { source: driver });
  const loaded = once('Page.loadEventFired');
  await send('Page.navigate', { url: URL_ });
  await loaded;
  await evaluate('document.fonts.ready.then(() => new Promise((r) => setTimeout(r, 300)))');

  const rect = await evaluate(`(() => { const r = document.querySelector('.desk').getBoundingClientRect();
    return { x: r.left + scrollX, y: r.top + scrollY, width: r.width, height: r.height }; })()`);
  const first = await evaluate('window.__frame(0)');
  if (!first.timers) throw new Error('The demo did not start; is the desk centered in the 1500×900 viewport?');

  const dt = 1000 / FPS;
  const total = Math.round((TICKS * 60) / dt);
  const posterFrame = Math.round((POSTER_TICK * 60) / dt);
  for (let f = 0; f < total; f++) {
    if (f > 0) {
      const state = await evaluate(`window.__frame(${dt})`);
      if (state.timers !== 1) throw new Error(`expected one demo timer, found ${state.timers}`);
    }
    const shot = await capture({ ...rect, scale: 1 });
    fs.writeFileSync(path.join(frames, `f${String(f).padStart(5, '0')}.png`), Buffer.from(shot.data, 'base64'));
    if (f === posterFrame) fs.copyFileSync(path.join(frames, `f${String(f).padStart(5, '0')}.png`), path.join(work, 'poster.png'));
    if (f % 60 === 0) process.stdout.write(`\rframe ${f + 1}/${total}`);
  }
  process.stdout.write(`\rframe ${total}/${total}\n`);
} finally {
  ws.close();
  chrome.kill();
}

const mp4 = path.join(site, 'assets', 'hark-demo.mp4');
const poster = path.join(site, 'assets', 'hark-demo-poster.jpg');
execFileSync('swift', [path.join(here, 'encode.swift'), frames, mp4, String(FPS)], { stdio: 'inherit' });
execFileSync('sips', ['-s', 'format', 'jpeg', '-s', 'formatOptions', '82', path.join(work, 'poster.png'), '--out', poster], { stdio: 'ignore' });
fs.rmSync(work, { recursive: true, force: true });
console.log(`wrote ${path.relative(process.cwd(), mp4)} and ${path.relative(process.cwd(), poster)}`);
