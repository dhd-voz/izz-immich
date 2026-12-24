/* The scene: the rendered home server, its hot spots, the ember light and the camera.
   Built once and then only updated: App.render() runs every second, and rebuilding the
   DOM would restart the camera move and the breathing light. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t;
const still = matchMedia('(prefers-reduced-motion:reduce)');

/* Geometry in percent of the 1800x936 picture (docs/DESIGN.md).
   box: what can be pressed, at: the marker, tag: bottom of the name, z: how close the camera goes, to: where it ends up across the picture (50: the middle),
   edge: outline in picture pixels, used by the progress ring and by keyboard focus. */
const GEO = {
  phone:  { box: [3, 36.5, 14.4, 46.5], at: [10.2, 58.6], tag: 32.5, z: 1.6, edge: 'M160 361 254 353Q262 353 263 361L301 735Q302 743 294 744L122 767Q113 768 112 760L65 377Q64 369 72 368Z' },
  net:    { box: [16.4, 43, 6.4, 18], at: [19, 52], tag: 14.5, z: 1.7, edge: 'M342 441a46 46 0 1 1-.1 0Z' },
  immich: { box: [24.2, 17, 38.6, 60], at: [36.7, 39.6], tag: 14.5, z: 1.65, edge: 'M660 260a110 110 0 1 1-.1 0Z' },
  disk:   { box: [63, 17, 13, 60], at: [68.8, 32.8], tag: 14.5, z: 2.1, edge: 'M1233 247 1318 245Q1324 245 1324 251L1316 652Q1316 658 1310 658L1144 663Q1138 663 1138 657L1140 255Q1140 249 1146 249Z' },
  backup: { box: [81.6, 35, 9.4, 38], at: [87.9, 54.5], tag: 30.5, z: 1.9, to: 60, edge: 'M1530 337 1566 337Q1574 337 1580 342L1622 375Q1629 381 1629 389L1618 660Q1617 670 1608 670L1540 671Q1532 671 1527 665L1478 609Q1473 603 1473 595L1483 347Q1484 337 1494 337Z' },
};
const PARTS = Object.keys(GEO);
const NAME = { phone: ['Điện thoại', 'Phone'], net: ['Tailscale', 'Tailscale'], immich: ['Immich', 'Immich'], disk: ['Ổ chính', 'Main disk'], backup: ['Ổ sao lưu', 'Backup disk'], system: ['Máy chủ', 'Server'] };
const WORD = { ok: ['đang ổn', 'fine'], warn: ['nên xem', 'worth a look'], bad: ['cần sửa', 'needs a fix'], off: ['chưa dùng', 'not in use'], unknown: ['không rõ', 'unknown'] };

const Scene = App.scene = {
  parts: PARTS,
  name: p => t(...(NAME[p] || NAME.system)),
  word: st => t(...(WORD[st] || WORD.unknown)),
  /* An action belongs to the part that it works on. null: the whole machine. */
  partOf(action) {
    const [topic] = String(action || '').split('.');
    return { immich: 'immich', docker: 'immich', disk: 'disk', data: 'disk', backup: 'backup', tailscale: 'net' }[topic] || null;
  },
  /* One answer for the picture, the names and the texts. A detected problem outranks the part's own state;
     an old measurement outranks both, because it no longer says how the part is now. */
  state(p) {
    if (Scene.tone() === 'lost') return 'unknown';
    const i = App.issueOfPart(p); if (i) return App.issues().some(x => x.part === p && x.severity === 'critical') ? 'bad' : 'warn';
    const st = App.part(p).state; return WORD[st] ? st : 'unknown';
  },
  fact: p => Scene.tone() === 'lost' ? '' : App.T(App.part(p).fact),
  /* lost: the measurement is old or missing. dark: nothing to light up yet. on: normal. */
  tone() {
    if (S.session && S.session.paired === false) return 'dark';
    if (App.unknown()) return 'lost';
    return S.status.installed === false ? 'dark' : 'on';
  },
  /* 0..1, counted in finished steps, with the running step's own progress on top. null when no job runs. */
  progress() {
    const j = S.job; if (!App.busy()) return null;
    const n = j.steps.length; if (!n) return 0;
    let done = 0;
    for (const s of j.steps) {
      if (s.state === 'ok') done++;
      else if (s.state === 'run') { const p = j.progress[s.id]; if (p && p.total > 0) done += Math.min(1, p.done / p.total); }
    }
    return done / n;
  },
  /* First installation: the parts light up one after another. The installer may set the list itself. */
  lit: null,
  litParts() {
    if (Scene.tone() === 'on') return PARTS;
    if (Array.isArray(Scene.lit)) return Scene.lit;
    const p = S.job && S.job.job.action === 'immich.setup' ? Scene.progress() : null;
    return p == null ? [] : ['immich', 'disk', 'net', 'backup', 'phone'].slice(0, Math.floor(p * 5));
  },
};

/* ---------- build once ---------- */
let el = null, cam, bits = {};
function build(host) {
  el = host;
  const each = f => PARTS.map(f).join('');
  el.innerHTML = `<div class="pic"><div class="cam"><div class="ly" aria-hidden="true"><div class="im base"></div>${each(p => `<div class="im lit" data-part="${p}"></div>`)}${each(p => `<div class="im glow" data-part="${p}"></div>`)}${each(p => `<div class="im tint" data-part="${p}"></div>`)}<div class="ground"></div></div>
<svg class="wire" viewBox="0 0 1800 936" aria-hidden="true"><g class="line"><path d="M268 521Q326 494 446 441"/><circle cx="268" cy="521" r="4"/><circle cx="446" cy="441" r="4"/></g>
${each(p => `<path class="focus" data-part="${p}" d="${GEO[p].edge}"/><g class="ring" data-part="${p}"><path class="track" d="${GEO[p].edge}"/><path class="run" pathLength="100" d="${GEO[p].edge}"/></g>`)}</svg>
<div class="spots" role="group">${each(p => `<div class="spot" data-part="${p}"><button type="button" class="hs" id="hs-${p}" data-part="${p}" data-a="part:${p}" aria-pressed="false"></button><i class="lead"></i><i class="dot"></i><span class="tag" data-a="part:${p}" aria-hidden="true"><b></b><span></span></span></div>`)}</div></div></div>`;
  cam = el.querySelector('.cam');
  /* Positions go through the CSSOM, not through style="...": the page may be served with a policy that blocks inline styles. */
  for (const p of PARTS) {
    const g = GEO[p], q = c => el.querySelector(`${c}[data-part="${p}"]`), spot = q('.spot'), set = (e, o) => Object.entries(o).forEach(([k, v]) => e.style.setProperty(k, v));
    set(spot, { '--x': g.at[0] + '%', '--y': g.at[1] + '%', '--t': g.tag + '%' });
    set(q('.hs'), { left: g.box[0] + '%', top: g.box[1] + '%', width: g.box[2] + '%', height: g.box[3] + '%' });
    for (const c of ['.lit', '.tint']) set(q(c), { '--x': g.at[0] + '%', '--y': g.at[1] + '%' });
    bits[p] = { spot, hs: q('.hs'), name: spot.querySelector('b'), fact: spot.querySelector('.tag span'), glow: q('.glow'), tint: q('.tint'), lit: q('.lit'), ring: q('.ring'), run: q('.ring').querySelector('.run') };
  }
  const size = new ResizeObserver(room); size.observe(el); size.observe(App.$('#head'));
  /* Pressing beside the machine steps back again. */
  el.addEventListener('click', e => { if (S.sel && S.view === 'home' && !e.target.closest('[data-a]')) whole(); });
}

/* ---------- update ---------- */
const attr = (e, k, v) => { if (e.getAttribute(k) !== v) e.setAttribute(k, v); };
const text = (e, v) => { if (e.textContent !== v) e.textContent = v; };
const css = (e, k, v) => { if (e.style.getPropertyValue(k) !== v) e.style.setProperty(k, v); };
const wide = matchMedia('(min-width:1100px)');
let looked = null;

function update() {
  const host = App.$('#scene'); if (!host) return;
  if (host !== el) build(host);
  const tone = Scene.tone(), lit = Scene.litParts(), sel = GEO[S.sel] ? S.sel : null;
  attr(el, 'data-tone', tone); attr(el, 'data-sel', sel || '');
  attr(el.querySelector('.spots'), 'aria-label', t('Các bộ phận của máy', 'Parts of the server'));
  const on = App.busy() && tone !== 'lost' ? Scene.partOf(S.job.job.action) : null, done = Scene.progress();
  for (const p of PARTS) {
    const b = bits[p], st = Scene.state(p), fact = tone === 'dark' ? '' : Scene.fact(p), now = on === p ? t('đang làm, ', 'working, ') + Math.round(done * 100) + '%' : '';
    attr(b.spot, 'data-state', tone === 'dark' ? 'off' : st); for (const l of [b.glow, b.tint]) attr(l, 'data-state', tone === 'on' ? st : 'none');
    attr(b.lit, 'data-on', tone === 'dark' && lit.includes(p) ? '1' : '0');
    attr(b.hs, 'aria-pressed', String(sel === p));
    attr(b.hs, 'aria-label', [Scene.name(p), fact, now || Scene.word(tone === 'dark' ? 'off' : st)].filter(Boolean).join(', '));
    text(b.name, Scene.name(p)); text(b.fact, now || fact || (st === 'unknown' && tone === 'on' ? Scene.word(st) : ''));
    if (b.ring.classList.contains('on') !== (on === p)) b.ring.classList.toggle('on', on === p);
    if (on === p) css(b.run, 'stroke-dasharray', Math.max(1.5, done * 100).toFixed(1) + ' 100');
  }
  attr(el.querySelector('.line'), 'data-state', tone === 'dark' ? 'off' : Scene.state('net'));
  const g = sel && GEO[sel];
  css(cam, 'transform', g ? `translate(${((g.to || 50) - g.at[0] * g.z).toFixed(2)}%, ${(50 - g.at[1] * g.z).toFixed(2)}%) scale(${g.z})` : 'translate(0%, 0%) scale(1)');
  look(sel);
}

/* The sentence can be one line or three, and its words come from the server. The picture gets the height that is left,
   so that the names above the machine never run into the text. 52px: a name of two lines and its gap. */
function room() {
  if (!wide.matches || GEO[S.sel]) return;            // close up, the size stays as it was: the camera is at work
  const head = App.$('#head'), free = el.clientHeight - head.offsetHeight - 52;
  if (free > 0) css(el, '--h', Math.max(170, Math.floor(free / .875)) + 'px');
}

/* On a phone the picture is wider than the screen and can be swiped. It opens on the part that needs attention.
   Only a change moves it: the reader's own swipe is left alone. */
function look(sel) {
  if (wide.matches) { looked = null; return; }
  const first = App.issues().find(i => GEO[i.part] && i.severity !== 'info'), aim = sel ? 'sel' : Scene.tone() === 'on' && first ? first.part : 'box';
  if (looked === aim) return;
  const x = { sel: 50, phone: 34, net: 38, backup: 66 }[aim] || 50, pic = el.querySelector('.pic').offsetWidth;
  if (!pic) return;                                   // hidden on this page: aim when it is shown
  el.scrollTo({ left: pic * x / 100 - el.clientWidth / 2, behavior: looked && !still.matches ? 'smooth' : 'instant' });
  looked = aim;
}
addEventListener('resize', () => { looked = null; if (el) look(GEO[S.sel] ? S.sel : null); });

/* ---------- choosing a part ---------- */
function whole() { const was = S.sel; S.open = null; App.select(null); return was; }
App.on('whole', whole);
App.on('part', p => {
  if (S.view === 'home') { S.open = null; App.select(S.sel === p ? null : p); return; }
  /* Other pages keep their own part. A press on the machine there leads to the overview of that part. */
  addEventListener('hashchange', () => App.select(p), { once: true }); App.go('home');
});
document.addEventListener('keydown', e => {
  if (e.key !== 'Escape' || S.view !== 'home' || !S.sel || document.querySelector('dialog[open]')) return;
  const p = whole(), b = bits[p]; if (b) b.hs.focus({ preventScroll: true });
});
App.onRender(update);
})();
