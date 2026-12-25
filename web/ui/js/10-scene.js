/* The scene: the rendered home server, the pills that name its parts, and the camera.
   Built once and then only updated: App.render() runs every second, and rebuilding the
   DOM would restart the camera move and the change of light. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t;

/* Geometry in percent of the 1210x832 picture (docs/DESIGN.md; docs/scene/server.py renders it, docs/scene/crop.py prints these numbers).
   box: the part itself, for the camera and for a press on the picture. tag: where its name appears, in percent too; up: the name stands above that point. */
const W = 1000, H = 687.603;
const GEO = {
  immich: { box: [24, 18, 95.2, 93], tag: [84, 21], up: 1 },
  disk:   { box: [26.5, 44, 77, 89], tag: [52, 94] },
  backup: { box: [35.3, 7.3, 83.2, 43], tag: [46, 6], up: 1 },
  phone:  { box: [4.5, 34.9, 24.9, 80.8], tag: [14.5, 84] },
};
/* These have no object of their own: the picture shows where they are at work. */
const AT = { phone: 'phone', net: 'phone', immich: 'immich', system: 'immich', disk: 'disk', backup: 'backup' };
const PILLS = Object.keys(GEO), PARTS = ['phone', 'net', 'immich', 'disk', 'backup', 'system'];
const HOME = [2, 2, 98, 98];
/* The lights, in pixels of the picture: the strip of the server, one light for each bay, the strip and the light of the backup disk. */
const LAMPS = {
  nas: '326.7,345.7 919.5,430.7 919.2,439.8 326.9,354.2',
  bay1: '575.8,430.4 583.5,431.6 583.8,506.0 576.2,504.8', bay2: '884.4,476.6 892.6,477.8 890.4,554.7 882.3,553.4',
  bay3: '576.4,563.4 583.9,564.7 584.2,637.1 576.8,635.8', bay4: '880.6,613.9 888.7,615.3 886.7,690.1 878.6,688.6',
  box: '453.6,191.1 816.1,235.2 816.0,242.8 453.8,198.3', copy: '782.7,264.4 790.9,265.4 790.1,312.5 782.0,311.5',
};
const NAME = { phone: ['Điện thoại', 'Phone'], net: ['Truy cập từ xa', 'Remote access'], immich: ['Immich', 'Immich'], disk: ['Ổ đĩa', 'Disks'], backup: ['Ổ sao lưu', 'Backup disk'], system: ['Máy chủ', 'Server'] };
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
  /* Every part of the picture is a button of its own. Its name is hidden while all is well and stays on screen when it needs a look. */
  el.innerHTML = `<div class="cam" aria-hidden="true"><div class="ly"><div class="im"></div>
<svg class="lamps" viewBox="0 0 1210 832"><defs><filter id="glow" x="0" y="0" width="1210" height="832" filterUnits="userSpaceOnUse"><feGaussianBlur stdDeviation="8"/></filter></defs>${Object.entries(LAMPS).map(([k, p]) => `<g data-lamp="${k}"><polygon class="gl" points="${p}" filter="url(#glow)"/><polygon points="${p}"/></g>`).join('')}</svg></div><div class="halo"></div></div>
<div class="spots" role="group">${PILLS.map(p => `<button type="button" class="hs" id="hs-${p}" data-part="${p}" data-a="part:${p}"></button>`).join('')}${PILLS.map(p => `<div class="tag" data-for="${p}" aria-hidden="true"><b></b><span></span><i class="run"><u></u></i></div>`).join('')}</div>`;
  cam = el.querySelector('.cam');
  /* Positions go through the CSSOM, not through style="...": the page may be served with a policy that blocks inline styles. */
  for (const p of PILLS) {
    const tag = el.querySelector(`.tag[data-for=${p}]`);
    bits[p] = { hs: el.querySelector(`.hs[data-part=${p}]`), tag, name: tag.querySelector('b'), fact: tag.querySelector('span'), run: tag.querySelector('u') };
  }
  new ResizeObserver(() => aim(true)).observe(el);
  /* Pressing beside the machine steps back again. */
  el.addEventListener('click', e => { if ((S.sel || S.open) && S.view === 'home' && !e.target.closest('[data-a]')) whole(); });
}
const place = (e, b) => { css(e, 'left', b[0] + '%'); css(e, 'top', b[1] + '%'); css(e, 'width', b[2] - b[0] + '%'); css(e, 'height', b[3] - b[1] + '%'); };

/* ---------- camera ---------- */
let was = '';
/* Fits a box of the picture into the place that the scene has now. */
function aim(resized) {
  if (!el) return;
  const w = el.clientWidth, h = el.clientHeight; if (!w || !h) return;
  const doing = App.busy() && Scene.tone() !== 'lost' ? AT[Scene.partOf(S.job.job.action)] : null;
  const part = AT[S.sel] || null, box = part ? GEO[part].box : HOME;
  const fit = (b, kw, kh) => Math.min(w * kw / ((b[2] - b[0]) / 100 * W), h * kh / ((b[3] - b[1]) / 100 * H)), home = fit(HOME, 1, .86);
  const s = part ? Math.min(fit(box, .94, .8), home * 1.8) : home;
  const x = w / 2 - (box[0] + box[2]) / 200 * W * s, y = h / 2 - (box[1] + box[3]) / 200 * H * s, key = [x, y, s, w].map(v => v.toFixed(3)).join();
  attr(el, 'data-near', part ? '1' : ''); attr(el, 'data-cam', part || '');
  attr(el, 'data-busy', doing ? '1' : ''); if (doing) { const b = GEO[doing].box, mx = (b[2] - b[0]) * .25, my = (b[3] - b[1]) * .25; place(el.querySelector('.halo'), [b[0] - mx, b[1] - my, b[2] + mx, b[3] + my]); }
  if (key !== was) {
    was = key;
    if (resized) { css(cam, 'transition', 'none'); }
    css(cam, 'transform', `translate(${x.toFixed(2)}px,${y.toFixed(2)}px) scale(${s.toFixed(4)})`);
    if (resized) { void cam.offsetWidth; css(cam, 'transition', ''); }
    const px = (e, k, v) => css(e, k, v.toFixed(1) + 'px');
    for (const p of PILLS) {
      const b = GEO[p].box, e = bits[p].hs;
      px(e, 'left', x + b[0] / 100 * W * s); px(e, 'top', y + b[1] / 100 * H * s); px(e, 'width', (b[2] - b[0]) / 100 * W * s); px(e, 'height', (b[3] - b[1]) / 100 * H * s);
    }
  }
  if (part) return;
  /* The names keep inside the scene, also when their text changed. */
  for (const p of PILLS) {
    const g = GEO[p], e = bits[p].tag, tw = e.offsetWidth, th = e.offsetHeight;
    css(e, 'left', Math.round(Math.max(6, Math.min(w - tw - 6, x + g.tag[0] / 100 * W * s - tw / 2))) + 'px');
    css(e, 'top', Math.round(Math.max(4, Math.min(h - th - 4, y + g.tag[1] / 100 * H * s - (g.up ? th : 0)))) + 'px');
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
    const mark = now ? 'ok' : tone === 'dark' ? 'off' : st; attr(b.hs, 'data-state', mark); attr(b.tag, 'data-state', mark); b.hs.disabled = tone === 'dark';
    attr(b.hs, 'aria-label', [Scene.name(p), fact, now || Scene.word(tone === 'dark' ? 'off' : st)].filter(Boolean).join(', '));
    text(b.name, Scene.name(p)); text(b.fact, /^v\d/.test(show) ? show : show.charAt(0).toUpperCase() + show.slice(1));
    for (const e of [b.hs, b.tag]) if (e.classList.contains('on') !== (on === p)) e.classList.toggle('on', on === p);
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
for (const go of [() => { was = ''; aim(true); }]) { document.fonts.ready.then(go); document.fonts.addEventListener('loadingdone', go); }      // the names have another width in the real font
})();
