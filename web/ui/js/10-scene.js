/* The scene: the rendered home server, the pills that name its parts, and the camera.
   Built once and then only updated: App.render() runs every second, and rebuilding the
   DOM would restart the camera move and the change of light. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t;

/* Geometry in percent of the 1800x1012 picture (docs/DESIGN.md).
   at: where the line of the pill ends. line: its length in px, dn: the pill hangs below the part.
   box: the part itself, for the camera and for a press on the picture. */
const W = 1000, H = 562.222;
const GEO = {
  phone:  { at: [11.6, 33.4], box: [5.5, 31, 20, 77] },
  immich: { at: [46.2, 37], box: [24, 33, 70, 79] },
  disk:   { at: [33.6, 56], dn: 1, box: [26, 47, 57, 74] },
  backup: { at: [85.4, 51.8], box: [73, 49, 97, 75] },
};
/* These have no object of their own: the picture shows where they are at work. */
const AT = { phone: 'phone', net: 'phone', immich: 'immich', system: 'immich', disk: 'disk', backup: 'backup' };
const PILLS = Object.keys(GEO), PARTS = ['phone', 'net', 'immich', 'disk', 'backup', 'system'];
const HOME = [0, 20, 100, 96], CLOSE = [23.6, 27, 71.4, 82];     // whole scene, the server alone
/* The lights, in pixels of the picture: the strip of the server, one light for each bay, the strip and the light of the backup disk. */
const LAMPS = {
  nas: '485.8,484.8 1034.3,535.9 1033.7,542.4 485.2,491.4',
  bay1: '712.1,544.7 718.8,545.1 716.2,589.3 709.5,588.9', bay2: '980.2,570.7 987,571.1 984,618.3 977.2,617.8',
  bay3: '707.1,630.8 713.8,631.2 711.2,675.4 704.5,675', bay4: '974.3,661.6 981.1,662.1 978.1,708.4 971.3,708',
  box: '1360.1,593.9 1666.5,623.6 1665.9,629.7 1359.5,600', copy: '1619.4,648.5 1625.6,649.1 1622.1,692.4 1615.9,691.9',
};
const NAME = { phone: ['Điện thoại', 'Phone'], net: ['Truy cập từ xa', 'Remote access'], immich: ['Immich', 'Immich'], disk: ['Ổ chính', 'Main disk'], backup: ['Ổ sao lưu', 'Backup disk'], system: ['Máy chủ', 'Server'] };
const WORD = { ok: ['đang ổn', 'all good'], warn: ['nên xem', 'needs attention'], bad: ['cần sửa', 'fix now'], off: ['chưa dùng', 'not in use'], unknown: ['không rõ', 'unknown'] };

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
    if (p === 'system') return 'ok';
    const st = App.part(p).state; return WORD[st] ? st : 'unknown';
  },
  fact: p => Scene.tone() === 'lost' || p === 'system' ? '' : App.T(App.part(p).fact),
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
  /* The state of each bay with a disk, the main disk first, without the backup disk. The picture has four bays: the last one answers for all further disks.
     An older tool does not list them; then only the main disk is known. */
  drives() {
    const d = S.status && Array.isArray(S.status.drives) ? S.status.drives.map(x => x.state) : [], worst = l => ['bad', 'warn', 'unknown'].find(x => l.includes(x)) || 'ok';
    return !d.length ? [Scene.state('disk')] : d.length > 4 ? [...d.slice(0, 3), worst(d.slice(3))] : d;
  },
  /* The colour of every light: ok green, warn amber, bad red, off. A bay without a disk stays dark.
     Each bay shows its own disk. The strip tells the worst of the server itself; the backup disk speaks for itself. */
  look() {
    const tone = Scene.tone(), lit = Scene.litParts(), o = Object.fromEntries(Object.keys(LAMPS).map(k => [k, 'off'])), bays = Scene.drives();
    if (tone === 'lost') return o;
    if (tone === 'dark') {
      if (lit.includes('immich')) o.nas = 'ok';
      if (lit.includes('disk')) bays.forEach((_, i) => { o['bay' + (i + 1)] = 'ok'; });
      if (lit.includes('backup')) o.box = o.copy = 'ok';
      return o;
    }
    const lamp = st => ['ok', 'warn', 'bad'].includes(st) ? st : 'off', own = ['disk', 'immich', 'system'].map(Scene.state);
    bays.forEach((st, i) => { o['bay' + (i + 1)] = lamp(st); });
    o.nas = lamp(['bad', 'warn', 'unknown', 'off'].find(x => own.includes(x)) || 'ok');
    o.box = lamp(Scene.state('backup'));
    const b = S.status && S.status.backup, there = b ? b.disk_present : null;     // null or missing: not known, the issue decides
    o.copy = there === false || (there == null && App.issues().some(i => i.code === 'BACKUP_DISK_OFFLINE')) ? 'off' : o.box;     // the disk is not there: its strip warns, its own light is dark
    return o;
  },
};

/* ---------- build once ---------- */
let el = null, cam, bits = {};
function build(host) {
  el = host;
  /* A press on the picture is a shortcut for the mouse; the pills and the list carry the names and the keyboard. */
  el.innerHTML = `<div class="cam" aria-hidden="true"><div class="ly"><div class="im nas"></div><div class="im copy"></div>
<svg class="lamps" viewBox="0 0 1800 1012"><defs><filter id="glow" x="0" y="0" width="1800" height="1012" filterUnits="userSpaceOnUse"><feGaussianBlur stdDeviation="9"/></filter></defs>${Object.entries(LAMPS).map(([k, p]) => `<g data-lamp="${k}"><polygon class="gl" points="${p}" filter="url(#glow)"/><polygon points="${p}"/></g>`).join('')}</svg></div><div class="halo"></div>
${PILLS.map(p => `<div class="zone" data-part="${p}" data-a="part:${p}"></div>`).join('')}</div>
<div class="spots" role="group">${PILLS.map(p => `<button type="button" class="hs ${GEO[p].dn ? 'dn' : ''}" id="hs-${p}" data-part="${p}" data-a="part:${p}"><span><b></b><span></span></span>${App.ic('right', 18)}<i class="run"><u></u></i></button>`).join('')}</div>`;
  cam = el.querySelector('.cam');
  /* Positions go through the CSSOM, not through style="...": the page may be served with a policy that blocks inline styles. */
  for (const p of PILLS) {
    const hs = el.querySelector(`.hs[data-part=${p}]`), b = GEO[p].box; place(el.querySelector(`.zone[data-part=${p}]`), b);
    bits[p] = { hs, name: hs.querySelector('b'), fact: hs.querySelector('span span'), run: hs.querySelector('u') };
  }
  new ResizeObserver(() => aim(true)).observe(el);
  /* Pressing beside the machine steps back again. */
  el.addEventListener('click', e => { if ((S.sel || S.open) && S.view === 'home' && !e.target.closest('[data-a]')) whole(); });
}
const place = (e, b) => { css(e, 'left', b[0] + '%'); css(e, 'top', b[1] + '%'); css(e, 'width', b[2] - b[0] + '%'); css(e, 'height', b[3] - b[1] + '%'); };

/* ---------- camera ---------- */
const slim = matchMedia('(max-width:699.98px)');
let was = '';
/* Fits a box of the picture into the place that the scene has now. On a phone the server fills the width by itself. */
function aim(resized) {
  if (!el) return;
  const w = el.clientWidth, h = el.clientHeight; if (!w || !h) return;
  const doing = App.busy() && Scene.tone() !== 'lost' ? AT[Scene.partOf(S.job.job.action)] : null, first = App.issues().find(i => i.severity !== 'info' && AT[i.part]);
  let part = AT[S.sel] || null;
  if (!part && slim.matches) { const p = doing || (Scene.tone() === 'on' && first ? AT[first.part] : null); if (p === 'backup' || p === 'phone') part = p; }
  if (slim.matches && (part === 'immich' || part === 'disk')) part = null;
  const box = part ? GEO[part].box : !slim.matches ? HOME : CLOSE;
  const home = Math.min(w * .985 / W, h * .9 / ((HOME[3] - HOME[1]) / 100 * H));
  const bw = (box[2] - box[0]) / 100 * W, bh = (box[3] - box[1]) / 100 * H;
  let s = part ? Math.min(w * .72 / bw, h * .78 / bh) : slim.matches ? Math.min(w / bw, h * 1.02 / bh) : home;
  if (part && !slim.matches) s = Math.min(s, home * 1.7);
  const cx = (box[0] + box[2]) / 200 * W, cy = (box[1] + box[3]) / 200 * H, x = w / 2 - cx * s, y = h / 2 - cy * s, key = [x, y, s].map(v => v.toFixed(3)).join();
  attr(el, 'data-near', part ? '1' : '');
  if (part || slim.matches) { const l = el.querySelector('.ly'), m = part && !['immich', 'disk'].includes(part) ? GEO[part].box : CLOSE; css(l, '--x0', m[0] - .3 + '%'); css(l, '--x1', m[2] - .4 + '%'); }
  attr(el, 'data-busy', doing ? '1' : ''); if (doing) { const b = GEO[doing].box, mx = (b[2] - b[0]) * .25, my = (b[3] - b[1]) * .25; place(el.querySelector('.halo'), [b[0] - mx, b[1] - my, b[2] + mx, b[3] + my]); }
  if (key === was) return;
  was = key;
  if (resized) { css(cam, 'transition', 'none'); }
  css(cam, 'transform', `translate(${x.toFixed(2)}px,${y.toFixed(2)}px) scale(${s.toFixed(4)})`);
  if (resized) { void cam.offsetWidth; css(cam, 'transition', ''); }
  if (part || slim.matches) return;
  for (const p of PILLS) {
    const g = GEO[p], b = bits[p].hs, at = g.at, l = g.dn ? Math.round(s * H * (.88 - at[1] / 100)) : 26, half = b.offsetWidth / 2 + 8;
    const px = x + at[0] / 100 * W * s, py = y + at[1] / 100 * H * s + (g.dn ? l : -l);
    css(b, 'left', Math.max(half, Math.min(w - half, px)).toFixed(1) + 'px'); css(b, 'top', py.toFixed(1) + 'px'); css(b, '--l', l + 'px');
  }
}

/* ---------- update ---------- */
const attr = (e, k, v) => { if (e.getAttribute(k) !== v) e.setAttribute(k, v); };
const text = (e, v) => { if (e.textContent !== v) e.textContent = v; };
const css = (e, k, v) => { if (e.style.getPropertyValue(k) !== v) e.style.setProperty(k, v); };

function update() {
  const host = App.$('#scene'); if (!host) return;
  if (host !== el) build(host);
  const tone = Scene.tone(), look = Scene.look();
  attr(el, 'data-tone', tone); attr(el, 'data-sel', PARTS.includes(S.sel) ? S.sel : '');
  attr(el.querySelector('.spots'), 'aria-label', t('Các bộ phận của máy', 'Parts of the server'));
  for (const e of el.querySelectorAll('[data-lamp]')) attr(e, 'data-on', look[e.dataset.lamp]);
  const on = App.busy() && tone !== 'lost' ? AT[Scene.partOf(S.job.job.action)] : null, done = Scene.progress(), rank = ['bad', 'warn', 'unknown', 'off', 'ok'];
  for (const p of PILLS) {
    const b = bits[p]; let st = Scene.state(p), fact = tone === 'dark' ? '' : Scene.fact(p);
    /* A phone gets in through Tailscale, so the pill of the phone also speaks for the connection. */
    if (p === 'phone' && tone === 'on') { const n = Scene.state('net'); if (['bad', 'warn'].includes(n) && rank.indexOf(n) < rank.indexOf(st)) { st = n; fact = 'Tailscale: ' + (Scene.fact('net') || Scene.word(n)); } }
    if (p === 'immich' && st === 'ok' && fact) fact = t('Đang chạy, ', 'Running, ') + fact;
    const now = on === p ? t('Đang làm, ', 'Working, ') + Math.round(done * 100) + '%' : '', show = now || fact || (tone === 'dark' ? '' : Scene.word(st));
    attr(b.hs, 'data-state', now ? 'ok' : tone === 'dark' ? 'off' : st); b.hs.disabled = tone === 'dark';
    attr(b.hs, 'aria-label', [Scene.name(p), fact, now || Scene.word(tone === 'dark' ? 'off' : st)].filter(Boolean).join(', '));
    text(b.name, Scene.name(p)); text(b.fact, /^v\d/.test(show) ? show : show.charAt(0).toUpperCase() + show.slice(1));
    if (b.hs.classList.contains('on') !== (on === p)) b.hs.classList.toggle('on', on === p);
    if (on === p) css(b.run, 'width', Math.max(3, done * 100).toFixed(1) + '%');
  }
  aim(false);
}

/* ---------- choosing a part ---------- */
function whole() { const p = S.sel; S.open = null; App.select(null); return p; }
App.on('whole', whole);
App.on('part', p => {
  if (Scene.tone() === 'dark') return;                // nothing is installed or paired yet: there is no part to show
  /* The backup has a page of its own. While something is wrong with it, the problem comes first. */
  const go = p === 'backup' && !App.unknown() && !App.issueOfPart('backup') ? () => App.go('backup') : () => App.select(p);
  if (S.view === 'home') { S.open = null; return go(); }
  if (S.view === 'backup' && p === 'backup') return;
  /* Other pages keep their own part. A press on the machine there leads to the overview of that part. */
  addEventListener('hashchange', go, { once: true }); App.go('home');
});
App.onRender(update);
document.fonts.ready.then(() => { was = ''; aim(true); });
})();
