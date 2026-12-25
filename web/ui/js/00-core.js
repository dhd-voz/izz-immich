/* izz-immich web UI: core. Text, state, rendering, events. No knowledge of the
   data source: js/05-demo.js or js/06-live.js provides App.data. */
(() => {
'use strict';
const store = {
  get(k) { try { return localStorage.getItem('izz-' + k); } catch { return null; } },
  set(k, v) { try { localStorage.setItem('izz-' + k, v); } catch { /* private mode: keep it for this page only */ } },
};
const q = new URLSearchParams(location.search);
const $ = s => document.querySelector(s);

const App = window.App = {
  $, store, query: q,
  s: { status: null, age: null, stale: false, offline: false, session: null, history: null, activity: null,
       job: null, view: 'home', sel: null, open: null,
       lang: [q.get('lang'), store.get('lang')].find(l => l === 'vi' || l === 'en') || ((navigator.languages || [navigator.language]).some(l => /^vi\b/i.test(l)) ? 'vi' : 'en'), tech: (q.get('tech') || store.get('tech')) === '1' },
  data: null, views: {}, actions: {}, hooks: [], regions: {},
};
const S = App.s;

/* ---------- text and numbers ---------- */
App.t = (vi, en) => S.lang === 'en' ? en : vi;
App.T = o => o == null ? '' : typeof o === 'string' ? o : (o[S.lang] || o.vi || o.en || '');
App.esc = s => String(s ?? '').replace(/[&<>"']/g, c => '&#' + c.charCodeAt(0) + ';');
const loc = () => S.lang === 'en' ? 'en-GB' : 'vi-VN';
App.num = (x, d = 0) => x == null || Number.isNaN(+x) ? '?' : (+x).toLocaleString(loc(), { minimumFractionDigits: d, maximumFractionDigits: d });
App.gb = x => x == null ? '?' : x >= 1000 ? App.num(x / 1000, 1) + ' TB' : App.num(x, x < 100 ? 1 : 0) + ' GB';
App.clock = e => e ? new Date(e * 1000).toLocaleTimeString(loc(), { hour: '2-digit', minute: '2-digit', hour12: false }) : '?';
App.date = e => {
  if (!e) return '?';
  const d = new Date(e * 1000), n = new Date(), y = new Date(n - 864e5);
  if (d.toDateString() === n.toDateString()) return App.t('hôm nay', 'today');
  if (d.toDateString() === y.toDateString()) return App.t('hôm qua', 'yesterday');
  return d.toLocaleDateString(loc(), { day: 'numeric', month: S.lang === 'en' ? 'short' : 'numeric' });
};
App.ago = sec => {
  if (sec == null) return '?';
  sec = Math.max(0, Math.round(sec));
  if (sec < 60) return App.t(`${sec} giây trước`, `${sec} s ago`);
  if (sec < 3600) return App.t(`${Math.round(sec / 60)} phút trước`, `${Math.round(sec / 60)} min ago`);
  if (sec < 172800) return App.t(`${Math.round(sec / 3600)} giờ trước`, `${Math.round(sec / 3600)} h ago`);
  return App.t(`${Math.round(sec / 86400)} ngày trước`, `${Math.round(sec / 86400)} days ago`);
};

/* ---------- icons: one 24px grid, 1.6 stroke ---------- */
const P = {
  phone: '<rect x="7" y="3" width="10" height="18" rx="2.2"/><path d="M11 18h2"/>',
  net: '<circle cx="5" cy="12" r="2.3"/><circle cx="19" cy="6" r="2.3"/><circle cx="19" cy="18" r="2.3"/><path d="M7.200 11l9.600-4M7.200 13l9.600 4"/>',
  immich: '<rect x="6" y="4" width="15" height="12.500" rx="2"/><path d="M3 8v10a2 2 0 0 0 2 2h12M6.500 13.500l4-3.800 3.500 3.300 2.500-2.200 4.300 3.700"/>',
  disk: '<rect x="3" y="5" width="18" height="14" rx="2.400"/><path d="M3 14h18M7 16.600h.1M10 16.600h.1"/>',
  backup: '<rect x="6" y="3" width="12" height="18" rx="2.400"/><path d="M9.500 7h5M12 11v6M9.500 14.500 12 17l2.500-2.500"/>',
  system: '<rect x="4" y="4" width="16" height="16" rx="2.400"/><rect x="9" y="9" width="6" height="6" rx="1"/>',
  gauge: '<path d="M4.500 17a8.500 8.500 0 1 1 15 0M12 13l3.500-4"/>',
  home: '<path d="M4 11l8-7 8 7v8.500a1 1 0 0 1-1 1h-4.500v-6h-5v6H5a1 1 0 0 1-1-1z"/>',
  update: '<path d="M12 19V5M6 11l6-6 6 6"/>', settings: '<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>',
  log: '<path d="M5 6h14M5 12h14M5 18h8"/>', right: '<path d="M9 5l7 7-7 7"/>', left: '<path d="M15 5l-7 7 7 7"/>', down: '<path d="M5 9l7 7 7-7"/>',
  close: '<path d="M6 6l12 12M18 6L6 18"/>', check: '<path d="M5 12.500l4.500 4.500L19 7.500"/>', alert: '<path d="M12 5v9M12 18.200v.1"/>', wait: '<circle cx="12" cy="12" r="3.500"/>',
  spin: '<path d="M12 3a9 9 0 1 0 9 9"/>', shield: '<path d="M12 3l7.500 3v5.500c0 4.600-3.100 7.900-7.500 9.500-4.400-1.600-7.500-4.900-7.500-9.500V6z"/>',
  refresh: '<path d="M20 11a8 8 0 1 0-1 5M20 5v6h-6"/>', open: '<path d="M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5"/>',
  copy: '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/>', lock: '<rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/>',
  send: '<path d="M21 4L3 11.500l6.500 2.300L12 20.500z M9.500 13.800L21 4"/>',
  bolt: '<path d="M13 3L5 14h6l-1 7 8-11h-6z"/>', off: '<path d="M12 4v8M7 7a7.500 7.500 0 1 0 10 0"/>',
};
App.ic = (n, size = 24, cls = '') => `<svg class="ic ${cls}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${P[n] || P.wait}</svg>`;

/* ---------- registration ---------- */
App.view = (name, def) => { App.views[name] = def; };          // {title(), render(), mounted(el), wide, part}
App.on = (name, fn) => { App.actions[name] = fn; };             // data-a="name:arg"
App.region = (id, fn) => { App.regions[id] = fn; };             // html for a fixed element, redrawn only when it changed
App.onRender = fn => { App.hooks.push(fn); };                   // for parts that keep their own DOM (the scene)

/* ---------- status helpers ---------- */
App.unknown = () => S.offline || S.stale || !S.status || S.status.overall === 'unknown';
App.issues = () => (S.status && S.status.issues) || [];
App.issue = code => App.issues().find(i => i.code === code) || null;
App.part = name => (S.status && S.status.parts && S.status.parts[name]) || { state: 'unknown', fact: null };
App.issueOfPart = name => App.issues().find(i => i.part === name && i.severity !== 'info') || null;
App.busy = () => !!(S.job && S.job.job && S.job.job.state === 'running');

/* ---------- job events -> what the views show ---------- */
App.newJob = job => ({ job, events: [], next: 0, steps: [], progress: {}, links: [], measures: [], log: [], noReturn: null, result: null });
App.applyEvents = (j, events) => {
  for (const e of events) {
    j.events.push(e);
    if (e.type === 'steps') j.steps = e.steps.map(x => ({ ...x, state: 'todo' }));
    else if (e.type === 'step') { const x = j.steps.find(k => k.id === e.id); if (x) x.state = e.state; }
    else if (e.type === 'progress') j.progress[e.id] = e;
    else if (e.type === 'link') j.links.push(e);
    else if (e.type === 'measure') j.measures.push(e);
    else if (e.type === 'no_return') j.noReturn = e.id;
    else if (e.type === 'log') { j.log.push(e.line); if (j.log.length > 400) j.log.shift(); }
    else if (e.type === 'result') { j.result = e; j.job = { ...j.job, state: e.state, ended_at: e.t }; }
  }
  return j;
};

/* ---------- render ---------- */
let queued = false;
App.render = () => { if (queued) return; queued = true; queueMicrotask(() => { queued = false; draw(); }); };
function setHTML(el, html) {
  if (el._html === html) return false;
  const a = document.activeElement, id = a && el.contains(a) ? a.id : null, top = el.scrollTop;
  const pos = id && 'selectionStart' in a ? [a.selectionStart, a.selectionEnd] : null;
  el.innerHTML = html; el._html = html; el.scrollTop = top;
  if (id) { const n = document.getElementById(id); if (n) { n.focus({ preventScroll: true }); if (pos && pos[0] != null) try { n.setSelectionRange(...pos); } catch { /* not a text field */ } } }
  return true;
}
function draw() {
  const v = App.views[S.view] || App.views.home, root = document.documentElement;
  root.lang = S.lang; root.dataset.view = S.view; root.dataset.wide = v && v.wide ? '1' : '';
  root.dataset.mood = App.unknown() ? 'unknown' : S.status.overall; root.dataset.sel = S.sel || '';
  document.title = 'izz-immich' + (v && v.title ? ': ' + v.title() : '');
  for (const [id, fn] of Object.entries(App.regions)) { const el = document.getElementById(id); if (el) setHTML(el, fn()); }
  const page = $('#page');
  if (v && page) { const changed = setHTML(page, v.render()); if (changed && v.mounted) v.mounted(page); }
  for (const h of App.hooks) h();
}

/* ---------- navigation ---------- */
App.go = view => { if (location.hash.slice(1) !== view) location.hash = view; else route(); };
function route() {
  const v = location.hash.slice(1) || 'home';
  S.view = App.views[v] ? v : 'home'; S.open = null;
  S.sel = (App.views[S.view] || {}).part || null;
  App.render(); const p = $('#page'); if (p) p.scrollTop = 0;
  if (matchMedia('(max-width:760px)').matches) scrollTo(0, 0);
}
App.select = part => { S.sel = part; App.render(); };
addEventListener('hashchange', route);
App.route = route;

/* ---------- events ---------- */
document.addEventListener('click', ev => {
  const el = ev.target.closest('[data-a]'); if (!el || el.disabled) return;
  const [name, ...rest] = el.dataset.a.split(':'); const fn = App.actions[name];
  if (fn) { if (el.tagName === 'A') ev.preventDefault(); fn(rest.join(':'), el, ev); }
});
App.on('go', v => App.go(v));
App.on('select', p => App.select(p && p !== S.sel ? p : null));
App.on('lang', () => { S.lang = S.lang === 'vi' ? 'en' : 'vi'; store.set('lang', S.lang); App.render(); });
App.on('tech', () => { S.tech = !S.tech; store.set('tech', S.tech ? '1' : '0'); App.render(); });
App.on('refresh', async () => { await App.data.refresh(); App.toast(App.unknown() ? App.t('Vẫn chưa đo được.', 'Still couldn\'t check the server.') : App.t('Đã đo lại.', 'Checked just now.')); });
App.on('close-dialog', () => App.closeDialog());
App.on('copy', async (_, el) => {
  const text = el.dataset.copy || '';
  try { await navigator.clipboard.writeText(text); App.toast(App.t('Đã chép.', 'Copied.')); }
  catch { App.dialog({ title: App.t('Chép lệnh này', 'Copy this command'), body: `<pre tabindex="0">${App.esc(text)}</pre>` }); }
});

let sayTimer; App.say = m => { clearTimeout(sayTimer); sayTimer = setTimeout(() => { $('#say').textContent = m; }, 50); };
let toastTimer; App.toast = m => { $('#toast').innerHTML = `<div>${App.esc(m)}</div>`; App.say(m); clearTimeout(toastTimer); toastTimer = setTimeout(() => { $('#toast').innerHTML = ''; }, 4500); };
App.dialog = ({ title, body, actions = [], close = true }) => {
  const d = $('#dlg');
  d.innerHTML = `<h2 id="dlg-title">${App.esc(title)}</h2><div>${body}</div><div class="acts">${actions.map(a => `<button class="btn ${a.kind || ''}" ${a.id ? `id="${a.id}"` : ''} data-a="${a.a}" ${a.disabled ? 'disabled' : ''}>${App.esc(a.label)}</button>`).join('')}${close ? `<button class="btn line" data-a="close-dialog">${App.t('Đóng', 'Close')}</button>` : ''}</div>`;
  if (!d.open) d.showModal();
};
App.closeDialog = () => { const d = $('#dlg'); if (d.open) d.close(); };

/* ---------- start ---------- */
App.boot = async () => {
  document.body.insertAdjacentHTML('afterbegin', `
<a class="sr" href="#page-focus" data-a="skip">${App.t('Tới nội dung', 'Skip to content')}</a><div id="demo"></div>
<div id="app"><main id="stage"><div id="head"></div><div id="scene"></div><div id="controls"></div></main>
<section id="page" tabindex="-1"></section><nav id="dock" aria-label="izz-immich"></nav></div>
<dialog id="dlg" aria-labelledby="dlg-title"></dialog><div id="toast"></div><div id="say" class="sr" role="status" aria-live="polite"></div>`);
  App.on('skip', () => $('#page').focus());
  await App.data.init(); route();
};
document.addEventListener('DOMContentLoaded', () => App.boot());
})();
