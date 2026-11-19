/* Hark — landing page behavior.
 *
 * 1. The hero pill plays the ask-and-reply loop: listening → sent → waiting → replies.
 * 2. "Get started on macOS" → sign in (Google, Apple, Microsoft, GitHub) → download.
 */

// ---------------------------------------------------------------------------
// Config: fill these in before launch.
// ---------------------------------------------------------------------------
const CONFIG = {
  // Where the signed, notarized .dmg lives.
  downloadUrl: 'downloads/Hark.dmg',
  version: '',   // e.g. '1.0.0'. Shown as "Version 1.0.0 · 24 MB" when set.
  sizeMB: '',    // e.g. '24'

  // OAuth. The backend should handle GET {authBase}/{provider}?return_to=…,
  // run the provider's OAuth flow, set a session cookie, then redirect to
  // return_to (this page with #signed-in). GET {meUrl} returns {"email": "…"}.
  authBase: '/auth',
  meUrl: '/api/me',

  // Until that backend exists: skip the redirect and pretend sign-in worked,
  // so the flow can be clicked through locally.
  demoAuth: true,
};

const PROVIDER_NAMES = { google: 'Google', apple: 'Apple', microsoft: 'Microsoft', github: 'GitHub' };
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
    // In view: its bottom edge (where the pill is) on screen, and risen past the lower part.
    if (auto && r.bottom <= vh - 8 && r.top <= vh * 0.35) play();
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
// Get started: sign in → download
// ---------------------------------------------------------------------------
(function getStarted() {
  const signin = document.getElementById('signin');
  const download = document.getElementById('download-dialog');
  if (!signin || !download) return; // pages without the get-started flow (demo/hero.html)
  const errorBox = signin.querySelector('.auth-error');
  const who = download.querySelector('[data-who]');
  const dlArea = download.querySelector('.dl-area');
  const dlLink = download.querySelector('[data-download]');
  const meta = download.querySelector('[data-meta]');
  const filename = download.querySelector('[data-filename]');

  const SESSION_KEY = 'hark.signedIn';
  const store = {
    get() { try { return JSON.parse(sessionStorage.getItem(SESSION_KEY)); } catch { return null; } },
    set(v) { try { sessionStorage.setItem(SESSION_KEY, JSON.stringify(v)); } catch { /* private mode */ } },
  };

  // Download details
  dlLink.href = CONFIG.downloadUrl;
  filename.textContent = CONFIG.downloadUrl.split('/').pop();
  const bits = [];
  if (CONFIG.version) bits.push('Version ' + CONFIG.version);
  if (CONFIG.sizeMB) bits.push(CONFIG.sizeMB + ' MB');
  bits.push('Apple silicon', 'macOS 26+');
  meta.textContent = bits.join(' · ');

  function open(dialog) {
    for (const d of [signin, download]) if (d !== dialog && d.open) d.close();
    if (!dialog.open) dialog.showModal();
  }

  function showDownload(session) {
    who.innerHTML = '';
    if (session && session.email) {
      who.append('as ');
      const b = document.createElement('b');
      b.textContent = session.email;
      who.append(b);
    } else if (session && session.provider) {
      who.textContent = 'with ' + (PROVIDER_NAMES[session.provider] || session.provider);
    }
    dlArea.classList.remove('started');
    open(download);
  }

  document.querySelectorAll('[data-get-started]').forEach((btn) =>
    btn.addEventListener('click', () => {
      const session = store.get();
      if (session) showDownload(session);
      else { errorBox.hidden = true; open(signin); }
    }));

  signin.querySelectorAll('[data-provider]').forEach((btn) =>
    btn.addEventListener('click', () => {
      const provider = btn.dataset.provider;
      btn.setAttribute('aria-busy', 'true');
      errorBox.hidden = true;

      if (!CONFIG.demoAuth) {
        const returnTo = location.origin + location.pathname + '#signed-in';
        location.href = `${CONFIG.authBase}/${provider}?return_to=${encodeURIComponent(returnTo)}`;
        return;
      }
      // Demo: stand in for the OAuth round trip.
      setTimeout(() => {
        btn.removeAttribute('aria-busy');
        const session = { provider };
        store.set(session);
        showDownload(session);
      }, 700);
    }));

  dlLink.addEventListener('click', () => dlArea.classList.add('started'));
  download.querySelector('[data-retry]').addEventListener('click', () => dlLink.click());

  // Close buttons, and clicks on the dimmed backdrop.
  for (const d of [signin, download]) {
    d.querySelector('[data-close]').addEventListener('click', () => d.close());
    d.addEventListener('click', (e) => { if (e.target === d) d.close(); });
    d.addEventListener('close', () => d.querySelectorAll('[aria-busy]').forEach((b) => b.removeAttribute('aria-busy')));
  }

  // Back from the OAuth provider: /#signed-in
  if (location.hash === '#signed-in') {
    history.replaceState(null, '', location.pathname + location.search);
    fetch(CONFIG.meUrl, { credentials: 'include' })
      .then((r) => (r.ok ? r.json() : Promise.reject(r.status)))
      .then((me) => { const s = { email: me.email }; store.set(s); showDownload(s); })
      .catch(() => {
        errorBox.textContent = 'Sign-in didn’t go through. Please try again.';
        errorBox.hidden = false;
        open(signin);
      });
  }
})();
