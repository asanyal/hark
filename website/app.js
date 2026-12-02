/* Hark — landing page behavior.
 *
 * 1. The demo video plays once it's in view.
 * 2. "Get started on macOS" downloads the DMG straight away. Sign-in happens later, in the app.
 */

// ---------------------------------------------------------------------------
// Config
// ---------------------------------------------------------------------------
const CONFIG = {
  // Where every "Get started on macOS" / "Download" link points: the latest build in the
  // Cloudflare R2 bucket hark-downloads. Each release uploads Hark-<version>.dmg (kept for
  // rollback) and replaces Hark.dmg. Once the API is up, point this at its /download
  // endpoint, which counts the download and redirects here. (The links in index.html say
  // the same, so the download works even before this script runs.)
  downloadUrl: 'https://pub-fd58d78886104a43af03f12ec9310a4f.r2.dev/Hark.dmg',
};

const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)').matches;

// ---------------------------------------------------------------------------
// Hero pill
// ---------------------------------------------------------------------------
(function heroPill() {
  const zone = document.querySelector('.pill-zone');
  if (!zone) return;
  const desk = zone.closest('.desk');
  const transcript = zone.querySelector('[data-transcript]');
  const wait = zone.querySelector('[data-wait]');
  const caption = zone.querySelector('[data-caption]');
  const replies = [...zone.querySelectorAll('.reply')];
  const full = transcript.textContent;
  const spoken = [
    'Skip the shoes; fit is personal.',
    'A ten-visit pass to Sam’s gym says “keep going” better than gear.',
  ];

  // One tick = 60 ms. The loop: listen → send → wait → three replies stack up →
  // a click plays Instinct's → focus moves to the note, which shows A/B/C. ~26 s.
  const TYPE = 12, SENT = 76, WAITING = 96, REPLIES = 136;
  const AIM = 204, PRESS = 218, SPEAK = 224, SPEAK_2 = 262, COMPARE = 312, LOOP = 440;
  // Camera (demo/hero.html, the video source): zoom in on the pill while you talk, back
  // out for the replies, in again for the click and the spoken reply, out for A/B/C.
  const ZOOM_TYPE = [10, WAITING], ZOOM_CLICK = [194, 286];
  let t = 0, timer = null;

  function render() {
    const phase = t < SENT ? 'listening' : t < WAITING ? 'sent' : t < REPLIES ? 'waiting'
      : t < SPEAK ? 'replies' : 'speaking';
    if (zone.dataset.phase !== phase) zone.dataset.phase = phase;
    if (phase === 'listening') transcript.textContent = full.slice(0, Math.max(0, Math.min(full.length, t - TYPE)));
    const cam = t >= ZOOM_TYPE[0] && t < ZOOM_TYPE[1] ? 'type'
      : t >= ZOOM_CLICK[0] && t < ZOOM_CLICK[1] ? 'click' : 'wide';
    if (desk.dataset.cam !== cam) desk.dataset.cam = cam;
    if (phase === 'waiting') wait.textContent = Math.max(1, Math.floor((t - WAITING) * 0.06) + 1) + 's';
    for (const r of replies) r.hidden = t < Number(r.dataset.at);
    zone.classList.toggle('aim', t >= AIM && t < SPEAK);
    zone.classList.toggle('press', t >= PRESS && t < SPEAK);

    const line = t < SPEAK_2 ? spoken[0] : spoken[1];
    if (phase === 'speaking' && caption.textContent !== line) {
      caption.textContent = line;
      caption.classList.remove('swap');
      void caption.offsetWidth; // restart the fade-in
      caption.classList.add('swap');
    }
    const scene = t >= COMPARE ? 'compare' : 'note';
    if (desk.dataset.scene !== scene) desk.dataset.scene = scene;
  }

  function start() { if (!timer) timer = setInterval(() => { t = (t + 1) % LOOP; render(); }, 60); }
  function stop() { clearInterval(timer); timer = null; }

  if (reduceMotion) { zone.dataset.phase = 'listening'; return; } // a still frame: full transcript

  // Play from the top once the desktop sits in the middle of the screen with its
  // pill fully in view. Keep looping while it's on screen; once it scrolls away,
  // rewind, so the next visit starts from the beginning again.
  let armed = true; // rewound, waiting for the desktop to be centered

  function rewind() { stop(); t = 0; render(); armed = true; }

  function check() {
    const d = desk.getBoundingClientRect();
    const p = zone.getBoundingClientRect();
    const vh = window.innerHeight;
    if (d.bottom <= 0 || d.top >= vh) { if (!armed) rewind(); return; }
    const centered = p.bottom <= vh * 0.92 && d.top <= vh * 0.35 && d.bottom >= vh * 0.5;
    if (armed && centered) { armed = false; start(); }
  }

  render();
  check();
  // Scrolling moves it; so can layout shifts (fonts loading), which the observer catches.
  window.addEventListener('scroll', check, { passive: true });
  window.addEventListener('resize', check);
  new IntersectionObserver(check, { threshold: [0, 0.25, 0.5, 0.75, 0.9, 1] }).observe(desk);
  if (document.fonts) document.fonts.ready.then(check);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stop();
    else if (!armed) start();
  });
})();

// ---------------------------------------------------------------------------
// Demo video: plays from the top once it's in view, rewinds when it leaves
// ---------------------------------------------------------------------------
(function demoVideo() {
  const video = document.querySelector('.demo-video');
  if (!video || reduceMotion) return;
  video.muted = true; // browsers only autoplay muted video

  let auto = true;     // we drive it until the viewer pauses it themselves
  let ours = 0;        // play/pause events we caused, so we can tell them from the viewer's
  let playing = false;

  function play() {
    if (playing) return;
    playing = true;
    ours++;
    video.play().catch(() => { playing = false; ours = Math.max(0, ours - 1); });
  }
  function rewind() {
    if (!playing && video.currentTime === 0) return;
    if (!video.paused) { ours++; video.pause(); }
    playing = false;
    video.currentTime = 0;
  }

  // The viewer takes over with the controls: a pause we didn't cause stops autoplay;
  // pressing play again hands it back.
  video.addEventListener('play', () => { if (ours) { ours--; return; } playing = true; auto = true; });
  video.addEventListener('pause', () => {
    if (ours) { ours--; return; }
    playing = false;
    if (!video.ended) auto = false;
  });

  function check() {
    const r = video.getBoundingClientRect();
    const vh = window.innerHeight;
    if (r.bottom <= 0 || r.top >= vh) { if (auto) rewind(); return; }
    // Plays once most of it is on screen; in the hero that's right away.
    const visible = Math.min(r.bottom, vh) - Math.max(r.top, 0);
    if (auto && visible >= r.height * 0.6) play();
  }

  window.addEventListener('scroll', check, { passive: true });
  window.addEventListener('resize', check);
  new IntersectionObserver(check, { threshold: [0, 0.25, 0.5, 0.75, 1] }).observe(video);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden && playing) { ours++; video.pause(); playing = false; } else check();
  });
  check();
})();

// ---------------------------------------------------------------------------
// Tap and talk: assistants get picked one by one while the voice wave plays
// ---------------------------------------------------------------------------
(function talkScene() {
  const scene = document.querySelector('.talk-scene');
  if (!scene) return;
  const picks = [...scene.querySelectorAll('[data-pick]')];
  const count = scene.querySelector('[data-count]');
  const render = (n) => {
    picks.forEach((p, i) => p.classList.toggle('on', i < n));
    count.textContent = String(n);
  };
  if (reduceMotion) { render(picks.length); return; }

  const beats = [1, 2, 3, 3, 3]; // Instinct is the default; add Muse, then Folk, hold, repeat
  let beat = 0, timer = null;
  render(beats[0]);
  const start = () => {
    if (timer) return;
    timer = setInterval(() => { beat = (beat + 1) % beats.length; render(beats[beat]); }, 1300);
  };
  const stop = () => { clearInterval(timer); timer = null; };
  new IntersectionObserver(([entry]) => (entry.isIntersecting ? start() : stop())).observe(scene);
})();

// ---------------------------------------------------------------------------
// Download links: every "Get started on macOS" / "Download" link starts the DMG download
// ---------------------------------------------------------------------------
(function downloads() {
  document.querySelectorAll('[data-download]').forEach((a) => { a.href = CONFIG.downloadUrl; });
})();
