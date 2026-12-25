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

/* Sample data for the mockup. Same interface as 06-live.js; runs no command.
   ?s=ok|patch|warn|bad|update|updatefail|offline|setup|pair   ?speed=10 */
(() => {
'use strict';
const App = window.App, S = App.s, t2 = (vi, en) => ({ vi, en });
const SPEED = +App.query.get('speed') || 1, H = 3600, D = 86400;
const now = () => Math.floor(Date.now() / 1000);
const at = (daysAgo, h, m = 0) => { const d = new Date(); d.setDate(d.getDate() - daysAgo); d.setHours(h, m, 0, 0); return Math.floor(d / 1000); };
const SC = [['ok', t2('Mọi thứ ổn', 'All good')], ['patch', t2('Có bản vá bảo mật', 'Security update available')], ['v4', t2('Có Immich v4', 'Immich v4 available')], ['warn', t2('Sao lưu hỏng, Immich vẫn chạy', 'Backup failing, Immich running')], ['bad', t2('Có 3 lỗi, bấm sửa', '3 problems to fix')],
  ['update', t2('Đang cập nhật', 'Updating')], ['updatefail', t2('Cập nhật thất bại', 'Update failed')], ['offline', t2('Mất kết nối', 'Connection lost')], ['setup', t2('Cài lần đầu', 'First-time setup')], ['pair', t2('Ghép thiết bị mới', 'Pair a new device')]];
let sc, W, timer = null, plans = {};

/* ---------- the pretend machine ---------- */
function reset(name) {
  clearInterval(timer); timer = null; plans = {};
  sc = name;
  const old = ['patch', 'update', 'updatefail'].includes(sc);
  W = { installed: sc !== 'setup', free: sc === 'bad' ? 1.2 : 214, immich: sc !== 'bad', backup: !['bad', 'warn', 'setup'].includes(sc), backupOn: sc !== 'setup', ver: old ? 'v3.3.5' : 'v3.4.3', cleaned: false, tries: 0, remote: sc !== 'setup', patched: false, pin: sc !== 'pair' && sc !== 'setup', admin: sc !== 'setup', updateFailed: false };
  S.offline = false; S.stale = false; S.job = null; S.sel = null; S.open = null;
  S.session = sc === 'pair' ? { paired: false } : { paired: true, csrf: 'demo', device: { id: 'd1', name: App.t('Máy tính ở bàn làm việc', 'Desk computer') }, pin_set: W.pin };
  S.activity = sc === 'setup' ? [] : [
    { at: at(0, 3, 21), device: App.t('Lịch tự động', 'Nightly schedule'), title: ['bad', 'warn'].includes(sc) ? t2('Sao lưu hằng đêm', 'Nightly backup') : t2('Sao lưu hằng đêm', 'Nightly backup'), state: ['bad', 'warn'].includes(sc) ? 'failed' : 'succeeded' },
    { at: at(4, 20, 14), device: App.t('Máy tính ở bàn làm việc', 'Desk computer'), title: t2('Khôi phục thử bản sao lưu', 'Test restore'), state: 'succeeded' },
    { at: at(9, 9, 30), device: App.t('Điện thoại', 'Phone'), title: t2('Dọn 6,1 GB image Docker cũ', 'Cleared 6.1 GB of old Docker images'), state: 'succeeded' }];
  S.history = history(); measure();
  if (sc === 'offline') { S.offline = true; S.age = 14 * 60 + 8; S.status.measured_at -= S.age; }
  if (sc === 'update' || sc === 'updatefail') { play('immich.update', { version: 'v3.4.3' }, 2); }
}
function history() {
  const n = 30, disk = [], nights = [], cpu = [];
  for (let i = 0; i < n; i++) {
    const day = n - 1 - i;
    const d = new Date(at(day, 12) * 1000), iso = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
    nights.push({ date: iso, state: ['bad', 'warn'].includes(sc) && day < 2 && !(W.backup && day === 0) ? 'failed' : day === 17 ? 'partial' : 'ok' });
  }
  for (let q = 120; q >= 0; q--) { const i = (120 - q) / 4, v = sc === 'bad' ? 62 - i * 1.55 - (i > 20 ? (i - 20) * 1.52 : 0) : 243 - i * .97 + (i > 11 ? 9 : 0) - (i > 19 ? 9 * Math.min(1, (i - 19) / 8) : 0); disk.push([now() - q * 6 * H, +(q ? Math.max(1.2, v) : W.free).toFixed(1)]); }
  /* CPU every hour, busy while the nightly backup runs; disk every six hours, stepping down with new photos. */
  for (let h = 30 * 24; h >= 0; h--) { const e = now() - h * H, k = new Date(e * 1000).getHours(); cpu.push([e, +(k === 3 ? 34 + h % 9 : 5 + (h * 7) % 6 + (k > 18 ? 6 : 0)).toFixed(1)]); }
  return sc === 'setup' ? { disk: [], nights: [], cpu: [] } : { disk, nights, cpu };
}
const sets = () => !W.backupOn ? [] : (W.backup ? [0, 1, 2, 3] : [2, 3, 4]).map(d => { const e = at(d, 3, 17), x = new Date(e * 1000); return { id: `${x.getFullYear()}${String(x.getMonth() + 1).padStart(2, '0')}${String(x.getDate()).padStart(2, '0')}-031700`, at: e, version: d > 1 ? 'v3.3.5' : W.ver, assets: 48212 - d * 42, state: 'ok' }; });

/* ---------- problems ---------- */
const ISS = {
  DISK_FULL: () => ({ code: 'DISK_FULL', severity: 'critical', part: 'disk', title: t2(`Ổ chính chỉ còn ${App.num(W.free, 1)} GB`, `Main disk has only ${W.free} GB left`), summary: t2('Nguyên nhân gốc. Sửa mục này trước.', 'This is the root cause. Fix it first.'),
    why: t2('Image Docker cũ sau các lần cập nhật và nhật ký hệ thống đã chiếm 23,7 GB. Khi hết chỗ, database của Immich tự dừng để tránh ghi hỏng.', 'Old Docker images and system logs are taking up 23.7 GB. When the disk is full, the Immich database shuts itself down to protect your data.'),
    evidence: [{ label: t2('Còn trống', 'Free'), get value() { return App.num(1.2, 1) + ' / 480 GB'; } }, { label: t2('Cần ít nhất', 'Minimum needed'), value: '20 GB' }, { label: t2('Dọn được an toàn', 'Safe to remove'), get value() { return App.gb(23.7); } }],
    blocked_by: [], action: { id: 'disk.clean', args: { items: 'images,journal,apt' }, label: t2('Dọn 23,7 GB', 'Free up 23.7 GB'), risk: 'medium' }, guide: null, security: false, tech: '/dev/nvme0n1p2  ext4  480G  /\npostgres: could not write to file "pg_wal/xlogtemp.31": No space left on device' }),
  IMMICH_DOWN: b => ({ code: 'IMMICH_DOWN', severity: 'critical', part: 'immich', title: t2('Immich không phản hồi', 'Immich isn\'t responding'), summary: b ? t2('Do ổ chính đầy.', 'The disk is full.') : t2('Đã có chỗ trống, khởi động lại được rồi.', 'There\'s enough space again, so it can be restarted.'),
    why: t2('Database dừng vì hết chỗ nên Immich dừng theo. Nếu Immich hiện trang tạo tài khoản quản trị, đừng tạo: trang đó hiện ra khi chưa nối được database, không có nghĩa là mất ảnh.', 'The database ran out of space and took Immich down with it. If Immich asks you to create an admin account, don\'t: that page appears when the database can\'t be reached. It doesn\'t mean your photos are gone.'),
    evidence: [{ label: t2('Dịch vụ đang chạy', 'Services running'), value: '2 / 4' }, { label: t2('Tệp ảnh đếm được trên ổ', 'Photo files on disk'), get value() { return App.num(48212); } }, { label: t2('Trả lời', 'Response'), value: 'connection refused' }],
    blocked_by: b ? ['DISK_FULL'] : [], action: { id: 'immich.start', args: {}, label: t2('Khởi động lại Immich', 'Restart Immich'), risk: 'low' }, guide: null, security: false, tech: 'immich_server    Restarting (1) 12 seconds ago\nimmich_postgres  Restarting (1) 9 seconds ago\nGET 127.0.0.1:2283/api/server/ping -> connection refused' }),
  BACKUP_DISK_OFFLINE: b => ({ code: 'BACKUP_DISK_OFFLINE', severity: 'warning', part: 'backup', title: t2('Sao lưu hỏng 2 đêm liền', 'Backup failed 2 nights in a row'), summary: t2('Ảnh thêm trong 2 ngày qua mới có một bản.', 'Photos from the last 2 days have no backup copy.'),
    why: t2('Máy không thấy ổ sao lưu. Thường do lỏng dây USB hoặc ổ mất nguồn. Kiểm tra dây rồi bấm nút.', 'The server can\'t find the backup disk. It\'s usually a loose USB cable or a disk with no power. Check the cable, then press the button.'),
    evidence: [{ label: t2('Ổ đã đăng ký', 'Expected disk'), value: 'Elements 4 TB' }, { label: t2('Bản tốt gần nhất', 'Last good backup'), value: App.clock(at(2, 3, 17)) + ', ' + App.date(at(2, 3, 17)) }],
    blocked_by: b ? ['IMMICH_DOWN'] : [], action: { id: 'backup.mount', args: {}, label: t2('Gắn lại ổ và sao lưu', 'Reconnect disk and back up'), risk: 'low' }, guide: null, security: false, tech: 'izz-immich-backup.service: Failed with result \'exit-code\'\nexpected UUID=7c1e-a90f at /mnt/immich-backup, found: none' }),
  UPDATE_SECURITY: () => ({ code: 'UPDATE_SECURITY', severity: 'warning', part: 'immich', title: t2('Immich thiếu bản vá bảo mật', 'Immich needs a security update'), summary: t2('Nên cập nhật hôm nay.', 'Install it today.'),
    why: t2('Bản v3.3.5 có lỗi cho phép chạy mã lạ qua một tệp được tải lên. Bản v3.4.3 đã vá.', 'In v3.3.5, a malicious upload can run code on your server. v3.4.3 fixes this.'),
    evidence: [{ label: t2('Đang chạy', 'Running'), value: 'v3.3.5' }, { label: t2('Đã vá từ', 'Fixed in'), value: 'v3.4.3' }], blocked_by: [], action: { id: 'immich.update', args: { version: 'v3.4.3' }, label: t2('Cập nhật lên v3.4.3', 'Update to v3.4.3'), risk: 'high' }, guide: null, security: true, tech: 'https://github.com/immich-app/immich/releases/tag/v3.4.3' }),
  UPDATE_UNVERIFIED: () => ({ code: 'UPDATE_UNVERIFIED', severity: 'critical', part: 'immich', title: t2('Cập nhật chưa xác minh được', 'The update couldn\'t be verified'), summary: t2('Immich v3.4.3 đã khởi động nhưng chưa trả lời.', 'Immich v3.4.3 started but isn\'t responding.'),
    why: t2('Database có thể đã chuyển sang bản mới, nên không được quay về bản cũ bằng cách đổi phiên bản. Hãy để công cụ sửa trên bản mới. Nếu vẫn hỏng, khôi phục bộ sao lưu làm ngay trước khi cập nhật.', 'The database may already have been converted, so don\'t go back to the old version. Let the tool repair the new one. If that fails, restore the backup made just before the update.'),
    evidence: [{ label: t2('Đang ghim', 'Installed version'), value: 'v3.4.3' }, { label: t2('Bản sao lưu trước cập nhật', 'Backup before the update'), value: App.clock(now() - 900) }], blocked_by: [], action: { id: 'immich.repair', args: {}, label: t2('Sửa trên bản v3.4.3', 'Repair v3.4.3'), risk: 'medium' }, guide: null, security: false, tech: 'immich_server  Up 3 minutes (health: starting)\nGET /api/server/ping -> 502' }),
  BACKUP_OFF: () => ({ code: 'BACKUP_OFF', severity: 'warning', part: 'backup', title: t2('Chưa bật sao lưu', 'Backup is off'), summary: t2('Hỏng ổ chính là mất ảnh.', 'If the main disk fails, your photos are gone.'), why: t2('Ảnh mới có một bản duy nhất trên ổ chính. Cần một ổ khác để giữ bản thứ hai.', 'The main disk holds the only copy of your photos. You need a second disk for a backup.'), evidence: [{ label: t2('Ổ dùng được', 'Available disk'), value: 'Elements 4 TB' }], blocked_by: [], action: { id: 'backup.setup', args: { disk: '7c1e-a90f' }, label: t2('Bật sao lưu hằng đêm', 'Turn on nightly backup'), risk: 'high' }, guide: null, security: false, tech: '' }),
};
function measure() {
  if (S.offline) return;
  const full = W.free < 5, iss = [], n = now();
  if (W.installed) {
    if (full) iss.push(ISS.DISK_FULL());
    if (!W.immich) iss.push(W.updateFailed ? ISS.UPDATE_UNVERIFIED() : ISS.IMMICH_DOWN(full));
    if (!W.backupOn) iss.push(ISS.BACKUP_OFF()); else if (!W.backup) iss.push(ISS.BACKUP_DISK_OFFLINE(!W.immich));
    if (W.ver === 'v3.3.5' && W.immich) iss.push(ISS.UPDATE_SECURITY());
  }
  const st = (state, vi, en) => ({ state, fact: t2(vi, en) }), up = App.busy() && S.job.job.action === 'immich.update';
  S.status = { schema: 1, measured_at: n, tool_version: '4.1.0', ...(sc === 'ok' ? { telegram: { enabled: true, state: 'ok', recipients: 2, last_sent_at: at(1, 7, 0) } } : {}), installed: W.installed, overall: iss.some(i => i.severity === 'critical') ? 'bad' : iss.length ? 'warn' : 'ok',
    host: { name: 'photos', os: 'Ubuntu 24.04', cpus: 8, ram_gb: 32, uptime_s: 23 * D },
    parts: { phone: !W.installed || !W.admin ? st('off', 'chưa nối', 'not connected') : st('ok', '2 máy nối', '2 connected'), net: W.remote ? st('ok', 'đã nối', 'connected') : st('off', 'chưa bật', 'off'),
      immich: !W.installed ? st('off', 'chưa cài', 'not installed') : up ? st('ok', 'đang cập nhật', 'updating') : W.immich ? st(W.ver === 'v3.3.5' ? 'warn' : 'ok', W.ver, W.ver) : st('bad', 'đã dừng', 'stopped'),
      disk: st(full ? 'bad' : W.free < 20 ? 'warn' : 'ok', `còn ${App.num(W.free, W.free < 100 ? 1 : 0)} GB`, `${W.free} GB free`), backup: !W.backupOn ? st('off', 'chưa bật', 'off') : W.backup ? st('ok', 'còn mới', 'up to date') : st('warn', 'hỏng 2 đêm', 'last 2 nights failed') },
    metrics: { cpu_pct: App.busy() ? 46 : 7, ram_used_gb: 5.1, ram_total_gb: 32, temp_c: 48, disk_free_gb: W.free, disk_total_gb: 480, backup_free_gb: W.backup ? 2900 : null },
    immich: { version: W.installed ? W.ver : null, assets: W.immich && W.installed ? (W.admin ? 48212 : 0) : null, running: W.immich ? 4 : 2, required: 4, port: 2283 },
    backup: { enabled: W.backupOn, disk_present: W.backupOn ? W.backup : null, last_ok_at: sets()[0] ? sets()[0].at : null, next_at: W.backupOn ? at(-1, 3, 17) : null, disk_label: 'Elements 4 TB', sets: sets() },
    updates: [{ id: 'immich', current: W.ver, available: W.ver === 'v3.3.5' ? 'v3.4.3' : sc === 'v4' && W.ver === 'v3.4.3' ? 'v4.0.1' : null, security: W.ver === 'v3.3.5', action: 'immich.update' },
      ...[['ubuntu', '24.04', W.patched ? 0 : sc === 'patch' ? 4 : sc === 'v4' ? 23 : 0], ['docker', '29.10.2', 0], ['tailscale', '1.104.4', 0]].map(([id, current, n]) => ({ id, current, available: n ? App.t(`${n} bản vá`, `${n} patches`) : null, security: id === 'ubuntu', action: n ? 'system.update' : null })),
      { id: 'tool', current: '4.1.0', available: null, security: false, action: 'tool.update' }],
    issues: iss, links: W.installed ? [{ id: 'immich', url: 'https://photos.vi-du.ts.net' }, { id: 'tailscale', url: 'https://login.tailscale.com/admin/machines' }, { id: 'beszel', url: 'https://photos.vi-du.ts.net:8443' }, { id: 'dockhand', url: 'https://photos.vi-du.ts.net:9443' }] : [],
    drives: [{ name: 'nvme0n1', label: 'NVMe SSD', size_gb: 480, health: 'ok', state: full ? 'bad' : W.free < 20 ? 'warn' : 'ok' }, { name: 'sda', label: 'SSD', size_gb: 4000, health: 'ok', state: 'ok' }],
    disks: [{ uuid: 'aaaa-0001', label: 'NVMe 480 GB', size_gb: 480, free_gb: W.free, fstype: 'ext4', use: 'system', ok_for: ['data'] }, { uuid: 'bbbb-0002', label: 'SSD 4 TB', size_gb: 4000, free_gb: 3900, fstype: 'ext4', use: 'free', ok_for: ['data', 'backup'] }, { uuid: '7c1e-a90f', label: 'Elements 4 TB (USB)', size_gb: 4000, free_gb: 2900, fstype: 'ext4', use: W.backupOn ? 'backup' : 'free', ok_for: ['backup'] }], pending: null };
  S.age = 0; S.stale = false;
}

/* ---------- actions ---------- */
const st = (id, vi, en, cvi, cen, ms = 1800, x = {}) => ({ id, title: t2(vi, en), check: t2(cvi, cen), ms, ...x });
const JOBS = {
  'disk.clean': a => ({ title: t2('Dọn ổ chính', 'Free up space on the main disk'), risk: 'medium', minutes: 1, changes: [t2('Xoá image Docker không container nào dùng: 18,4 GB', 'Remove unused Docker images: 18.4 GB'), t2('Rút gọn nhật ký hệ thống còn khoảng 500 MB: 3,2 GB', 'Shrink system logs to about 500 MB: 3.2 GB'), t2('Xoá gói cài đặt Ubuntu đã dùng xong: 2,1 GB', 'Remove leftover Ubuntu packages: 2.1 GB')], warnings: [t2('Không động tới ảnh, database và bản sao lưu.', 'Your photos, database and backups are not touched.')],
    steps: [st('img', 'Xoá image Docker không dùng', 'Remove unused Docker images', 'Đo lại dung lượng trống', 'Free space goes up'), st('log', 'Thu gọn nhật ký hệ thống', 'Trim system logs', 'Đo lại dung lượng trống', 'Free space goes up'), st('apt', 'Xoá gói cài đặt Ubuntu cũ', 'Remove old Ubuntu packages', 'Đo lại dung lượng trống', 'Free space goes up'), st('chk', 'Kiểm tra còn ít nhất 20 GB', 'Check for 20 GB of free space', 'Đọc thẳng từ hệ thống tệp', 'Measured on the disk itself')],
    done() { W.free = 24.9; }, measure: ['Còn trống', 'Free space', App.gb(1.2), App.gb(24.9)], ok: t2('Ổ chính đã đủ chỗ', 'The main disk has enough space again'), okd: t2('Còn 24,9 GB, trên mức tối thiểu 20 GB.', '24.9 GB free, above the 20 GB minimum.') }),
  'immich.start': () => ({ title: t2('Khởi động lại Immich', 'Restart Immich'), risk: 'low', minutes: 1, changes: [t2('Khởi động lại đúng bản ' + W.ver, 'Start the same version ' + W.ver)], warnings: [],
    steps: [st('db', 'Kiểm tra database trước khi chạm vào', 'Check the database first', 'Có đủ tệp của database, đúng ổ', 'Database files are on the right disk'), st('up', 'Khởi động Immich', 'Start Immich', '4 trên 4 dịch vụ chạy ổn 30 giây', 'All 4 services stay up for 30 seconds', 2800), st('ping', 'Gọi thử Immich', 'Contact Immich', 'Immich trả lời hai lần', 'Immich responds twice'), st('cnt', 'Đếm lại ảnh', 'Count the photos', 'So với bản sao lưu tốt gần nhất', 'Same as the last good backup')],
    done() { W.immich = true; W.updateFailed = false; }, ok: t2('Immich đã chạy lại', 'Immich is running again'), okd: t2('4 dịch vụ chạy, đếm được 48.212 ảnh và video.', 'All 4 services are running. 48,212 photos and videos found.') }),
  'immich.repair': () => ({ ...JOBS['immich.start'](), title: t2('Sửa Immich', 'Repair Immich'), risk: 'medium', minutes: 4, changes: [t2('Tạo lại các dịch vụ của Immich, đúng bản đang ghim', 'Recreate the Immich services, keeping the current version')], warnings: [t2('Immich ngừng khoảng 1 phút.', 'Immich will be offline for about a minute.')], done() { W.immich = true; W.updateFailed = false; W.ver = 'v3.4.3'; } }),
  'backup.mount': () => ({ title: t2('Gắn lại ổ và sao lưu', 'Reconnect disk and back up'), risk: 'low', minutes: 6, changes: [], warnings: [],
    steps: [st('find', 'Tìm đúng ổ sao lưu', 'Find the backup disk', 'Khớp mã nhận dạng ổ đã đăng ký', 'It\'s the disk you chose', 1500, { fail: () => W.tries++ === 0 }), ...bkSteps()],
    done() { W.backup = true; S.history = history(); }, ok: t2('Đã sao lưu lại được', 'Backups are working again'), okd: t2('Bộ mới có database và 48.212 ảnh, đã đọc thử.', 'The new backup contains the database and 48,212 photos, and can be read.'),
    bad: t2('Máy vẫn chưa thấy ổ sao lưu', 'The server still can\'t find the backup disk'), badd: t2('Chưa có gì thay đổi. Rút dây USB, cắm sang cổng khác, chờ đèn ổ sáng rồi thử lại.', 'Nothing was changed. Plug the USB cable into another port, wait for the disk light to come on, then try again.') }),
  'backup.run': () => ({ title: t2('Sao lưu ngay', 'Back up now'), risk: 'low', minutes: 5, changes: [], warnings: [], steps: bkSteps(), done() { W.backup = true; S.history = history(); }, ok: t2('Sao lưu xong', 'Backup complete'), okd: t2('Đã đọc thử bộ mới: database và 48.212 ảnh.', 'The new backup contains the database and 48,212 photos, and can be read.') }),
  'backup.setup': a => ({ title: t2('Bật sao lưu hằng đêm', 'Turn on nightly backup'), risk: 'high', minutes: 8, changes: [t2('Ghi bản sao vào ổ Elements 4 TB lúc 03:17 mỗi đêm', 'Back up to Elements 4 TB every night at 03:17')], warnings: [t2('Không định dạng ổ, không xoá gì đang có trên ổ.', 'The disk won\'t be formatted, and nothing on it will be deleted.')], steps: [st('reg', 'Đăng ký ổ sao lưu', 'Register the backup disk', 'Gắn lại được theo mã nhận dạng', 'The server can find it again'), ...bkSteps(), st('tm', 'Hẹn giờ mỗi đêm', 'Set the nightly schedule', 'Lịch kế tiếp đã có', 'The next backup is scheduled')], done() { W.backupOn = true; W.backup = true; }, ok: t2('Sao lưu hằng đêm đã bật', 'Nightly backup is on'), okd: t2('Bộ đầu tiên đã đọc thử được.', 'The first backup is complete and can be read.') }),
  'backup.verify': () => ({ title: t2('Kiểm tra bản sao lưu', 'Verify the backup'), risk: 'low', minutes: 40, changes: [], warnings: [], steps: [st('hash', 'Đọc lại từng tệp', 'Read every file again', 'Mã băm khớp danh mục', 'Every file is intact', 5200, { gb: 612 })], done() {}, ok: t2('Bản sao lưu đọc được toàn bộ', 'The entire backup is readable'), okd: t2('48.212 tệp khớp mã băm.', 'All 48,212 files are intact.') }),
  'backup.restoretest': () => ({ title: t2('Khôi phục thử', 'Test restore'), risk: 'low', minutes: 6, changes: [], warnings: [], steps: [st('tmp', 'Mở một database tạm, tách khỏi Immich', 'Create a temporary database', 'Không có mạng, không đụng Immich', 'Kept apart from Immich'), st('load', 'Nạp bản sao lưu mới nhất', 'Load the latest backup', 'Không có lỗi lạ khi nạp', 'No unexpected errors', 2600), st('cnt', 'Đếm ảnh và so tệp', 'Count the photos', 'Khớp số ảnh lúc sao lưu', 'Same number as in the backup'), st('clr', 'Dọn database tạm', 'Remove the temporary database', 'Không còn gì sót lại', 'Nothing is left behind')], done() {}, ok: t2('Bản sao lưu khôi phục được', 'The backup can be restored'), okd: t2('Đếm được 48.212 ảnh trong bản nạp thử.', '48,212 photos found in the test copy.') }),
  'immich.update': a => { const v4 = /^v4\./.test(a.version || ''); return { title: t2('Cập nhật Immich lên ' + (a.version || 'v3.4.3'), 'Update Immich to ' + (a.version || 'v3.4.3')), risk: 'high', minutes: 8, changes: [t2('Sao lưu mới, đọc thử được mới đi tiếp', 'Make a new backup, and continue only if it can be read'), ...(v4 ? [t2('Khôi phục thử bản vừa sao lưu', 'Test restore that new backup')] : []), t2('Tải và khởi động bản ' + (a.version || 'v3.4.3'), 'Download and start ' + (a.version || 'v3.4.3'))], warnings: [t2('Immich ngừng khoảng 2 phút.', 'Immich will be offline for about 2 minutes.'), t2('Database chuyển đổi một chiều. Muốn quay về phải khôi phục bản sao lưu.', 'The database conversion can\'t be undone. The only way back is to restore the backup.'), ...(v4 ? [t2('Mọi điện thoại cần app Immich từ v3 trở lên.', 'Every phone needs Immich app v3 or later.')] : [])],
    steps: [st('chk', 'Kiểm tra máy đủ điều kiện', 'Check the server is ready', 'Immich khoẻ, đủ chỗ trống', 'Immich is healthy, with enough space'), st('bk', 'Sao lưu trước khi cập nhật', 'Back up first', 'Bộ mới đã đọc thử được', 'The new backup can be read', 2400), ...(v4 ? [st('rt', 'Khôi phục thử bản sao vừa làm', 'Test restore the new backup', 'Nạp được, đủ số ảnh', 'It loads, with every photo', 2600)] : []), st('dl', 'Tải bản mới', 'Download', 'Đúng mã băm đã công bố', 'The download is genuine', 7000, { gb: 1.9 }), st('mig', 'Khởi động và chuyển đổi database', 'Start and convert the database', 'Database báo đã xong', 'The database finishes converting', 5200, { nr: 1 }), st('ver', 'Kiểm tra bản mới', 'Check the new version', 'Trả lời, đúng phiên bản, đủ ảnh', 'Responding, right version, all photos', 2600, { fail: () => sc === 'updatefail' && !W.updateFailed })],
    done() { W.ver = a.version || 'v3.4.3'; if (sc === 'update') sc = 'ok'; }, failed() { W.updateFailed = true; W.immich = false; }, ok: t2('Immich đã lên ' + (a.version || 'v3.4.3'), 'Immich is now ' + (a.version || 'v3.4.3')), okd: t2('Trả lời bình thường, đếm đủ 48.212 ảnh và video.', 'It\'s responding, and all 48,212 photos and videos are there.'), bad: t2('Bản mới chưa trả lời', 'The new version isn\'t responding'), badd: t2('Bản sao lưu làm trước khi cập nhật vẫn còn. Đừng đổi về bản cũ. Bấm Xem cách sửa.', 'The backup made before the update is safe. Don\'t go back to the old version. Press See the fix.') }; },
  'system.update': a => { const n = a.what !== 'ubuntu' ? 1 : sc === 'v4' ? 23 : 4, name = { ubuntu: 'Ubuntu', docker: 'Docker', tailscale: 'Tailscale' }[a.what]; return { title: t2('Cập nhật ' + name, 'Update ' + name), risk: 'high', minutes: 5,
    changes: [t2(`Tải và cài ${n} gói, giữ nguyên tệp cấu hình của bạn`, `Download and install ${n} package${n > 1 ? 's' : ''}, keeping your settings files`)], warnings: [...(a.what === 'docker' ? [t2('Immich ngừng khoảng 1 phút khi Docker khởi động lại.', 'Immich will be offline for about a minute while Docker restarts.')] : []), t2('Sau đó có thể cần khởi động lại máy. Máy không tự làm việc đó.', 'You may need to restart the server afterwards. It never restarts by itself.')],
    steps: [st('chk', 'Kiểm tra máy đủ điều kiện', 'Check the server is ready', 'Đủ chỗ trống, không có gói cài dở', 'Enough space, no half-installed packages'), st('lists', 'Đọc danh sách bản cập nhật', 'Refresh the list of updates', 'Lấy được danh sách mới', 'The new list arrived'), st('dl', 'Tải gói', 'Download the packages', 'Đủ gói, đúng chữ ký', 'All there and genuine', 3000, { gb: 0.3 }), st('inst', 'Cài đặt', 'Install', 'Không gói nào báo lỗi', 'No package reports an error', 4200), st('ver', 'Đo lại', 'Check again', 'Không còn gói nào đang chờ, Immich vẫn chạy', 'Nothing left waiting, Immich still running')],
    done() { if (a.what === 'ubuntu') W.patched = true; }, measure: ['Gói đang chờ', 'Packages waiting', String(n), '0'], ok: t2(name + ' đã được cập nhật', name + ' is up to date'), okd: t2('Đã đo lại, không còn gói nào đang chờ.', 'Checked again. Nothing is left waiting.') }; },
  'immich.setup': a => ({ title: t2('Cài Immich', 'Install Immich'), risk: 'high', minutes: 10, changes: [], warnings: [], steps: [st('dk', 'Cài Docker', 'Install Docker', 'Chạy thử được một container', 'A test runs', 2400), st('dl', 'Tải Immich v3.4.3', 'Download Immich v3.4.3', 'Đúng mã băm đã công bố', 'The download is genuine', 5200, { gb: 1.9 }), st('up', 'Khởi động Immich', 'Start Immich', '4 trên 4 dịch vụ chạy', 'All 4 services are running', 2200), ...(a.remote === 'tailscale' ? [st('ts', 'Mở truy cập từ xa qua Tailscale', 'Set up remote access with Tailscale', 'Địa chỉ riêng mở được, cổng ngoài vẫn đóng', 'Private address works, nothing is public', 2000, { link: 1 })] : []), ...(a.backup && a.backup !== 'later' ? [st('bk', 'Bật sao lưu và chạy thử', 'Turn on backup and test it', 'Bộ đầu tiên đọc thử được', 'The first set was read back', 2200)] : []), st('fin', 'Kiểm tra lần cuối', 'Final check', 'Immich trả lời trên máy này', 'Immich answers on this server')],
    done() { W.installed = true; W.immich = true; W.remote = a.remote === 'tailscale'; W.backupOn = W.backup = !!(a.backup && a.backup !== 'later'); }, ok: t2('Immich đã cài xong', 'Immich is installed'), okd: t2('Mọi bước đã được kiểm tra lại.', 'Every step was verified.') }),
};
function bkSteps() { return [st('dump', 'Sao lưu database', 'Back up the database', 'Tệp nén đọc được từ đầu đến cuối', 'The copy can be read in full', 2200), st('copy', 'Chép ảnh mới', 'Copy new photos', 'Đếm lại số tệp ở hai bên', 'Same number of files on both disks', 3400, { gb: 12.6 }), st('test', 'Kiểm tra bộ sao lưu', 'Check the backup', 'Số ảnh khớp Immich', 'Same number of photos as in Immich')]; }
const PLAIN = { 'docker.start': t2('Khởi động Docker', 'Start Docker'), 'data.mount': t2('Gắn lại ổ ảnh', 'Reconnect the photo disk'), 'backup.timer': t2('Bật lại lịch sao lưu', 'Turn nightly backups back on'),
  'tailscale.up': t2('Nối Tailscale', 'Connect Tailscale'), 'tailscale.serve': t2('Tạo địa chỉ riêng cho Immich', 'Create a private address for Immich'), 'tool.update': t2('Cập nhật izz-immich', 'Update izz-immich') };
for (const id of Object.keys(PLAIN)) JOBS[id] = () => ({ title: PLAIN[id], risk: id === 'tool.update' ? 'high' : 'low', minutes: 1, changes: [], warnings: [], steps: [st('a', 'Thực hiện', 'Do it', 'Đo lại', 'Check again')], done() { if (id.startsWith('tailscale')) W.remote = true; }, ok: t2('Đã xong', 'Done'), okd: t2('Đã đo lại sau khi làm.', 'Checked again afterwards.') });

function play(action, args, from = 0) {
  const j = JOBS[action](args), id = 'j' + Date.now(), t0 = now();
  S.job = App.newJob({ id, action, args, device: App.t('Trình duyệt này', 'This browser'), title: j.title, risk: j.risk, state: 'running', started_at: t0, ended_at: null });
  const emit = e => App.applyEvents(S.job, [{ t: now(), ...e }]);
  emit({ type: 'steps', steps: j.steps.map(({ id, title, check }) => ({ id, title, check })) });
  let i = 0, el = 0; for (; i < from; i++) emit({ type: 'step', id: j.steps[i].id, state: 'ok' });
  const begin = () => { const s = j.steps[i]; if (s.nr) emit({ type: 'no_return', id: s.id }); emit({ type: 'step', id: s.id, state: 'run' }); if (s.link) emit({ type: 'link', url: 'https://login.tailscale.com/a/vi-du', title: t2('Đăng nhập Tailscale', 'Sign in to Tailscale') }); emit({ type: 'log', line: `[demo] ${s.id}` }); };
  const end = (state, title, detail) => { clearInterval(timer); timer = null; emit({ type: 'result', state, title, detail }); S.activity = [{ at: now(), device: App.t('Trình duyệt này', 'This browser'), title: j.title, state }, ...(S.activity || [])]; measure(); App.say(App.T(title)); App.render(); };
  begin(); measure(); clearInterval(timer);
  timer = setInterval(() => {
    const s = j.steps[i]; el += 200 * SPEED;
    if (s.gb) emit({ type: 'progress', id: s.id, done: +(s.gb * Math.min(1, el / s.ms)).toFixed(1), total: s.gb, unit: 'GB' });
    if (el >= s.ms) {
      el = 0;
      if (s.fail && s.fail()) { emit({ type: 'step', id: s.id, state: 'fail' }); if (j.failed) j.failed(); return end('verify_failed', j.bad || t2('Chưa đạt', 'Not fixed'), j.badd || t2('', '')); }
      emit({ type: 'step', id: s.id, state: 'ok' }); i++;
      if (i >= j.steps.length) { j.done(); if (j.measure) emit({ type: 'measure', label: t2(j.measure[0], j.measure[1]), before: j.measure[2], after: j.measure[3] }); return end('succeeded', j.ok, j.okd); }
      begin(); App.say(App.T(j.steps[i].title));
    }
    App.render();
  }, 200);
  App.render(); return id;
}

/* ---------- the data interface ---------- */
const fail = (code, vi, en) => { const e = new Error(code); e.code = code; e.text = t2(vi, en); return Promise.reject(e); };
App.data = {
  demo: true,
  async init() { reset(SC.some(x => x[0] === App.query.get('s')) ? App.query.get('s') : 'ok'); setInterval(() => { if (S.offline) S.age++; else if (++S.age >= 30) measure(); App.render(); }, 1000); },
  async refresh() { if (S.offline) return; measure(); S.history = history(); App.render(); },
  async history() { return S.history; }, async activity() { return S.activity; },
  async plan(action, args) { if (App.busy()) return fail('BUSY', 'Đang có việc khác chạy. Đợi việc đó xong.', 'Another operation is running. Wait for it to finish.'); const j = JOBS[action](args || {}), id = 'p' + Math.random(); plans[id] = { action, args: args || {} }; return { plan_id: id, expires_at: now() + 300, plan: { action, risk: j.risk, title: j.title, changes: j.changes, warnings: j.warnings, minutes: j.minutes } }; },
  async run(plan_id, pin) { const p = plans[plan_id]; if (!p) return fail('PLAN_EXPIRED', 'Kế hoạch đã hết hạn. Làm lại từ đầu.', 'The plan expired. Start again.'); if (JOBS[p.action](p.args).risk === 'high' && !/^\d{6}$/.test(pin || '')) return fail('PIN_WRONG', 'Mã PIN gồm 6 số. Bản mẫu nhận 6 số bất kỳ.', 'The PIN has 6 digits. The mockup accepts any 6.'); delete plans[plan_id]; return { job_id: play(p.action, p.args) }; },
  async pinCheck() { S.session.pin_set = W.pin = true; App.render(); return true; },
  async pair(code, device) { if (!/^[A-Z0-9-]{6,}$/i.test(code)) return fail('CODE_WRONG', 'Mã quá ngắn. Bản mẫu nhận mã bất kỳ từ 6 chữ hoặc số, ví dụ DEMO12.', 'That code is too short. The mockup accepts any 6 letters or digits, such as DEMO12.'); S.session = { paired: true, csrf: 'demo', device: { id: 'd1', name: device || App.t('Thiết bị này', 'This device') }, pin_set: false }; W.pin = false; App.render(); },
  async devices() { return [{ id: 'd1', name: S.session.device ? S.session.device.name : '', last_seen: now(), current: true }, { id: 'd2', name: App.t('Điện thoại', 'Phone'), last_seen: now() - 5 * H, current: false }]; },
  async revoke(id, pin) { if (!/^\d{6}$/.test(pin || '')) return fail('PIN_WRONG', 'Mã PIN gồm 6 số. Bản mẫu nhận 6 số bất kỳ.', 'The PIN has 6 digits. The mockup accepts any 6.'); App.toast(App.t('Bản thật sẽ gỡ thiết bị này.', 'In the real version, this removes the device.')); }, async logout() { S.session = { paired: false }; App.render(); },
  adminCreated() { W.admin = true; measure(); App.render(); },
};
/* On the web site this page stands beside the real download, so it says what it is on every screen and leads there. */
const site = /^https?:$/.test(location.protocol);
App.region('demo', () => `<div><span>${App.t('Bản mẫu, số liệu giả. Mã PIN: 6 số bất kỳ.', 'Mockup with sample data. PIN: any 6 digits.')}</span><label><span class="sc">${App.t('Tình huống', 'Scenario')}</span> <select id="demo-sc" aria-label="${App.t('Tình huống', 'Scenario')}">${SC.map(([k, l]) => `<option value="${k}" ${k === (App._sc || App.query.get('s') || 'ok') ? 'selected' : ''}>${App.T(l)}</option>`).join('')}</select></label>
<button type="button" id="demo-lang" data-a="lang" lang="${S.lang === 'vi' ? 'en' : 'vi'}">${S.lang === 'vi' ? 'English' : 'Tiếng Việt'}</button>${site ? `<a id="demo-get" href="/${S.lang}#cai-moi">${App.t('Cài<span>&nbsp;lên máy của bạn</span>', 'Install<span>&nbsp;it on your server</span>')}</a>` : ''}</div>`);
/* The sample addresses lead nowhere. Say what the real button does instead of opening an error page. */
document.addEventListener('click', e => { const a = e.target.closest('a[target=_blank]'); if (a) { e.preventDefault(); App.toast(App.t('Bản mẫu không mở trang ngoài. Trên máy của bạn, nút này mở ' + new URL(a.href).host.replace('photos.vi-du.ts.net', 'Immich') + '.', 'The mockup opens no other page. On your server this opens ' + new URL(a.href).host.replace('photos.vi-du.ts.net', 'Immich') + '.')); } }, true);
document.addEventListener('change', e => { if (e.target.id === 'demo-sc') { App._sc = e.target.value; reset(App._sc); if (location.hash && location.hash !== '#home') location.hash = 'home'; else App.route(); } });
})();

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

/* The shell around every page (name, state, battery, round controls), the overview with its list, and the detail of each part. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic, Scene = App.scene;

/* ---------- facts used in several places ---------- */
const paired = () => !(S.session && S.session.paired === false);
const installed = () => !!S.status && S.status.installed !== false;
/* The overview hands its panel to the pairing or the installation page while one of them is due. */
const guest = () => !paired() ? 'pair' : S.status && S.status.installed === false ? 'setup' : null;
const guestView = () => App.views[guest()] || null;
const open = sev => App.issues().filter(i => i.severity === sev);
const stuck = i => (i.blocked_by || []).some(c => App.issue(c));
const patches = () => ((S.status && S.status.updates) || []).filter(u => u.security && u.available);
const UP = { immich: 'Immich', ubuntu: 'Ubuntu', docker: 'Docker', tailscale: 'Tailscale', tool: 'izz-immich' };
const link = id => { const l = ((S.status && S.status.links) || []).find(x => x.id === id); return l && /^https?:\/\//i.test(l.url) ? l.url : null; };
const n0 = x => App.num(x);
const has = x => x != null && Number.isFinite(+x);

/* ---------- the status sentence ---------- */
function sentence() {
  if (!paired()) return [t('Trình duyệt này chưa ghép với máy', 'This browser isn\'t paired yet'), t('Ghép một lần, sau đó mở là xem được ngay.', 'You only need to pair it once.')];
  if (!S.status && !S.offline) return [t('Đang đo máy', 'Checking the server'), ''];
  if (App.unknown()) {
    return [t('Không rõ tình trạng', 'Status unknown'), ''];
  }
  if (!installed()) return [t('Máy chưa cài Immich', 'Immich isn\'t installed yet'), t('Trả lời vài câu hỏi, phần còn lại máy tự làm.', 'Answer a few questions and the server does the rest.')];
  if (App.busy()) {
    return [t('Đang làm việc, đừng tắt máy', 'Working. Keep the server on.'), ''];
  }
  const bad = open('critical'), warn = open('warning'), n = bad.length + warn.length;
  /* The most common chain has a sentence of its own: it says what happened and why. */
  if (bad.length > 1 && App.issue('DISK_FULL') && Scene.state('immich') === 'bad') return [t('Immich đã dừng vì ổ chính đầy', 'Immich stopped: the main disk is full'), t(`Có ${n} việc cần sửa`, `${n} things to fix`)];
  if (n === 1) return [T((bad[0] || warn[0]).title), ''];
  if (bad.length) return [t(`Có ${n} việc cần sửa`, `${n} things to fix`), ''];
  if (n) return [t(`Có ${n} việc nên xem`, `${n} things worth a look`), ''];
  if (S.status.overall !== 'ok') return [t('Có điều cần xem lại', 'Something needs attention'), t('Máy báo chưa ổn nhưng chưa nêu được lý do.', 'The server reports a problem but can\'t say what it is.')];
  return [t('Mọi thứ đang ổn', 'All good'), ''];
}
/* Free space as a battery. Without a measurement the battery stays empty and says so. */
function battery() {
  const m = App.unknown() ? {} : (S.status && S.status.metrics) || {}, free = m.disk_free_gb, total = m.disk_total_gb, lvl = !has(free) ? '' : free < 5 ? 'st-bad' : free < 20 ? 'st-warn' : '';
  return `<p class="bat ${lvl}"><i class="bar" aria-hidden="true">${has(free) && total > 0 ? `<u data-w="${Math.max(3, pct(free, total))}"></u>` : ''}</i><span>${!has(free) ? t('Chưa đo được chỗ trống', 'Free space unknown') : lvl ? t('Chỉ còn ', 'Only ') + esc(App.gb(+free)) + t('', ' left') : t('Còn ', '') + esc(App.gb(+free)) + t('', ' free')}</span></p>`;
}
/* Pairing and the first installation come before Settings can be reached, so the language is offered right there, in its own words. */
App.langHTML = () => `<button type="button" class="lang" id="lang" data-a="lang" lang="${S.lang === 'vi' ? 'en' : 'vi'}">${S.lang === 'vi' ? 'English' : 'Tiếng Việt'}</button>`;
/* The way back stands at the top of every page but the overview. An open problem goes back to where it was opened. */
App.backHTML = () => {
  const b = (id, a, label) => `<button type="button" id="${id}" class="back" data-a="${a}">${ic('left', 20)}${label}</button>`, v = App.views[S.view];
  if (!paired()) return '';
  if (S.open && S.open !== '@job' && App.issue(S.open)) return b('iss-back', 'issue:', t('Quay lại', 'Back'));
  if (S.view === 'home') return S.sel && !guest() ? b('back', 'whole', t('Máy ở nhà', 'Home server')) : '';
  const own = v && v.back && v.back(); if (own) return b(...own);
  return b('back', 'up', t('Máy ở nhà', 'Home server'));
};
App.region('head', () => {
  const back = App.backHTML(), v = App.views[S.view];
  if (S.open && S.open !== '@job' && App.issue(S.open)) return back;
  if (S.view !== 'home') return `${back}${v && v.back && v.back() ? '' : `<h1>${esc(v && v.title ? v.title() : '')}</h1>`}${App.unknown() ? `<p class="st">${t('Không rõ tình trạng', 'Status unknown')}</p>` : ''}`;
  if (back) {
    if (App.issueDetail && App.issueDetail()) return back;
    const st = Scene.state(S.sel), fact = S.sel === 'system' ? '' : Scene.fact(S.sel);
    return `${back}<h1>${esc(Scene.name(S.sel))}</h1><p class="st st-${st}">${esc([fact, Scene.word(st)].filter(Boolean).join(', ').replace(/^(?!v\d)./, c => c.toUpperCase()))}</p>`;
  }
  const [a, b] = sentence(), tone = App.unknown() || App.busy() || !paired() || !installed() ? '' : open('critical').length ? 'st-bad' : open('warning').length || S.status.overall !== 'ok' ? 'st-warn' : '';
  return `<h1>${t('Máy ở nhà', 'Home server')}</h1><div class="top"><p class="st ${tone}">${esc(a)}${b ? `<span class="st2">${esc(b)}</span>` : ''}</p>${S.status && installed() && paired() ? battery() : ''}</div>`;
});

/* ---------- round controls ---------- */
App.region('controls', () => {
  if (S.view !== 'home' || S.sel || (S.open && S.open !== '@job') || guest() || !S.status || App.unknown() || S.job || open('critical').length) return '';
  const im = link('immich'), bk = (S.status.backup || {}).enabled && !App.issueOfPart('backup'), dot = patches().length ? `<u class="mk"></u><span class="sr">, ${t('có bản vá bảo mật', 'security update available')}</span>` : '';
  const btn = (id, icon, label, a, more = '', aria = '') => `<li><button type="button" id="qc-${id}" class="qc" data-a="${a}" ${aria ? `aria-label="${aria}"` : ''}><i>${ic(icon, 26)}</i><span>${label}${more}</span></button></li>`;
  return `<ul>${im ? `<li><a id="qc-open" class="qc" href="${esc(im)}" target="_blank" rel="noopener noreferrer"><i>${ic('open', 26)}</i><span>${t('Mở Immich', 'Open Immich')}</span></a></li>` : btn('open', 'open', t('Mở Immich', 'Open Immich'), 'part:immich')}
${bk ? btn('bk', 'backup', t('Sao lưu ngay', 'Back up now'), 'start:backup.run') : btn('bk', 'backup', t('Sao lưu', 'Backup'), 'go:backup')}
${btn('up', 'update', t('Cập nhật', 'Updates'), 'go:update', dot)}${btn('net', 'lock', t('Truy cập', 'Access'), 'part:net')}</ul>`;
});
/* The actions start: and fix: belong to 20-issues.js and 21-jobs.js. */

App.o = { has, n0, link, installed };             // facts that 12-dash.js shares

/* ---------- instruments ---------- */
const none = () => t('chưa đo được', 'unknown');
/* A straight scale from 0 to max. The needle is left out when there is no value: a needle at zero would be a lie. */
const scale = (val, max, extra = '') => `<div class="scale" aria-hidden="true">${[0, 25, 50, 75, 100].map(x => `<i class="tick" data-x="${x}"></i>`).join('')}${extra}${has(val) && max > 0 ? `<i class="fill" data-w="${pct(val, max)}"></i><i class="needle" data-x="${pct(val, max)}"></i>` : ''}</div>`;
const pct = (v, max) => Math.max(0, Math.min(100, v / max * 100)).toFixed(2);
/* One measured value with its scale. */
const gauge = (cls, name, val, unit, v, max) => `<li class="${cls}"><span>${name}</span>${val == null ? `<b class="no">${none()}</b>` : `<b>${val}${unit === '%' ? '' : ' '}${unit}</b>`}${scale(val == null ? null : v, max)}</li>`;

let night = null, hover = null;                       // the night being read: by keyboard, by pointer
const nights = () => (S.history && S.history.nights) || [];
const NIGHT = { ok: ['sao lưu đạt', 'backed up'], partial: ['sao lưu thiếu một phần', 'backup incomplete'], failed: ['sao lưu hỏng', 'backup failed'], none: ['không có bản sao lưu', 'no backup'] };
const day = s => { const m = /^(\d{4})-(\d\d)-(\d\d)$/.exec(s); return m ? (S.lang === 'en' ? new Date(+m[1], m[2] - 1, +m[3]).toLocaleDateString('en-GB', { day: 'numeric', month: 'short' }) : `${+m[3]}/${+m[2]}`) : String(s); };
const nightText = n => t(`Đêm ${day(n.date)}, `, `Night of ${day(n.date)}, `) + t(...(NIGHT[n.state] || ['không rõ', 'unknown']));

App.nightsHTML = () => {
  const ns = nights(), ok = ns.filter(n => n.state === 'ok').length, cur = night == null ? ns.length - 1 : Math.min(night, ns.length - 1); if (!ns.length) return '';
  return `<section class="ins"><h3>${t(`${ns.length} đêm qua`, `Last ${ns.length} nights`)}</h3><p class="nights-read" data-sum="${esc(t(`${ok} trên ${ns.length} đêm sao lưu đạt`, `${ok} of ${ns.length} nights good`))}"></p>
<div id="nights" class="nights" tabindex="0" role="slider" aria-label="${t('Đọc từng đêm', 'Browse the nights')}" aria-valuemin="1" aria-valuemax="${ns.length}" aria-valuenow="${cur + 1}" aria-valuetext="${esc(nightText(ns[cur]))}">${ns.map(n => `<i data-s="${esc(NIGHT[n.state] ? n.state : 'none')}"></i>`).join('')}</div>
<p class="ends" aria-hidden="true"><span>${esc(day(ns[0].date))}</span><span>${esc(day(ns[ns.length - 1].date))}</span></p></section>`;
};

/* Reading one night: the sentence above the bars changes, the bars stay as they are. */
function readNight() {
  const box = App.$('#nights'), out = document.querySelector('.nights-read'); if (!box || !out) return;
  const ns = nights(), i = hover != null ? hover : night != null && document.activeElement === box ? night : null, n = i == null ? null : ns[Math.min(i, ns.length - 1)];
  const html = n ? `<span class="n-${NIGHT[n.state] ? n.state : 'none'}">${esc(nightText(n))}</span>` : esc(out.dataset.sum);
  if (out._h !== html) { out.innerHTML = html; out._h = html; }
  [...box.children].forEach((e, k) => { const on = n && k === i; if (e.classList.contains('on') !== !!on) e.classList.toggle('on', !!on); });
  const v = ns[night == null ? ns.length - 1 : Math.min(night, ns.length - 1)], now = String(ns.indexOf(v) + 1);
  if (box.getAttribute('aria-valuenow') !== now) box.setAttribute('aria-valuenow', now);
  if (box.getAttribute('aria-valuetext') !== nightText(v)) box.setAttribute('aria-valuetext', nightText(v));
}
const nightAt = ev => { const r = App.$('#nights').getBoundingClientRect(), n = nights().length; return Math.max(0, Math.min(n - 1, Math.floor((ev.clientX - r.left) / r.width * n))); };
for (const type of ['pointermove', 'pointerdown']) document.addEventListener(type, ev => {
  const on = ev.target.closest && ev.target.closest('#nights'), k = on ? nightAt(ev) : null;
  if (k !== hover) { hover = k; readNight(); }
});
/* A finger leaves no hover behind, so the night that was tapped stays readable until something else is tapped. */
document.addEventListener('pointerout', ev => { if (ev.pointerType === 'mouse' && hover != null && !(ev.relatedTarget && ev.relatedTarget.closest && ev.relatedTarget.closest('#nights'))) { hover = null; readNight(); } });
document.addEventListener('focusin', ev => { if (ev.target.id === 'nights') { if (night == null) night = nights().length - 1; readNight(); } });
document.addEventListener('focusout', ev => { if (ev.target.id === 'nights') setTimeout(readNight); });
document.addEventListener('keydown', ev => {
  if (ev.target.id !== 'nights') return;
  const last = nights().length - 1, at = night == null ? last : night, to = { ArrowLeft: at - 1, ArrowDown: at - 1, ArrowRight: at + 1, ArrowUp: at + 1, PageDown: at - 7, PageUp: at + 7, Home: 0, End: last }[ev.key];
  if (to == null) return; ev.preventDefault(); night = Math.max(0, Math.min(last, to)); hover = null; readNight();
});

/* Positions from the data go through the CSSOM: the page may be served with a policy that blocks inline styles. */
App.onRender(() => {
  for (const e of document.querySelectorAll('#app [data-x]')) if (e._x !== e.dataset.x) { e._x = e.dataset.x; e.style.left = e._x + '%'; }
  for (const e of document.querySelectorAll('#app [data-w]')) if (e._w !== e.dataset.w) { e._w = e.dataset.w; e.style.width = e._w + '%'; }
  readNight();
});

/* ---------- overview page: the right panel ---------- */
const DONE = { succeeded: ['check', 'okc', ['đã kiểm tra', 'verified']], ok: ['check', 'okc', ['đã kiểm tra', 'verified']], verify_failed: ['alert', 'amber', ['chưa đạt', 'not achieved']], failed: ['alert', 'ember', ['không xong', 'failed']],
  interrupted: ['alert', 'amber', ['bị ngắt giữa chừng', 'interrupted']], needs_reboot: ['refresh', 'amber', ['chờ khởi động lại', 'waiting for a restart']], running: ['wait', '', ['đang chạy', 'running']] };
function activity(max) {
  const a = Array.isArray(S.activity) ? S.activity : (S.activity && S.activity.items) || [];
  if (!a.length) return `<p class="dim">${t('Chưa có việc nào được ghi lại.', 'Nothing here yet.')}</p>`;
  return `<ul class="rowlist acty">${a.slice(0, max).map(x => { const d = DONE[x.state] || ['wait', '', ['không rõ kết quả', 'result unknown']]; return `<li><span class="${d[1]}">${ic(d[0], 20)}</span><div><b>${esc(T(x.title))}</b><span>${t(...d[2])}, ${esc(App.date(x.at))} ${esc(App.clock(x.at))}</span></div></li>`; }).join('')}</ul>`;
}
const LINKS = { immich: ['immich', ['Immich', 'Immich'], ['Xem ảnh', 'See the photos']], tailscale: ['net', ['Tailscale', 'Tailscale'], ['Truy cập từ xa', 'Remote access']],
  beszel: ['system', ['Beszel', 'Beszel'], ['Biểu đồ theo dõi máy', 'Server charts']], dockhand: ['settings', ['Dockhand', 'Dockhand'], ['Quản lý container', 'Container manager']] };
const shortcuts = () => { const l = Object.keys(LINKS).filter(link); return l.length ? `<section><h3>${t('Mở nhanh', 'Shortcuts')}</h3><ul class="rowlist short">${l.map(id => `<li><a href="${esc(link(id))}" target="_blank" rel="noopener noreferrer">${ic(LINKS[id][0], 22)}<span><b>${t(...LINKS[id][1])}</b><span>${t(...LINKS[id][2])}</span></span>${ic('open', 18)}<span class="sr">${t('mở trong thẻ mới', 'opens in a new tab')}</span></a></li>`).join('')}</ul></section>` : ''; };
/* Something could not be measured, or is only worth knowing. Said here in full, because the issue list may be hidden. */
const notes = part => { const n = open('info').filter(i => !part || i.part === part); return n.length ? `<section><h3>${t('Chưa rõ', 'Couldn\'t be checked')}</h3><ul class="rowlist notes">${n.map(i => `<li><b>${esc(T(i.title))}</b>${i.summary ? `<span>${esc(T(i.summary))}</span>` : ''}${i.guide ? `<span>${esc(T(i.guide.text))}</span>` : ''}</li>`).join('')}</ul></section>` : ''; };

const kv = (rows, cls = '') => `<dl class="kv${cls}">${rows.filter(Boolean).map(([k, v]) => `<div><dt>${k}</dt><dd>${v === '' || v == null ? none() : esc(v)}</dd></div>`).join('')}</dl>`;
const when = e => e ? `${App.clock(e)}, ${App.date(e)}` : '';
/* The health of every disk, in the order of the bays. "Not known" is said, because its light is green as long as nothing bad is reported. */
const HEALTH = { ok: ['ổn', 'good'], warn: ['nên xem', 'needs a look'], bad: ['sắp hỏng', 'failing'] };
const drives = s => { const d = Array.isArray(s.drives) ? s.drives : []; return d.length ? `<h3>${t('Sức khoẻ từng ổ', 'Health of each disk')}</h3>` + kv(d.map((x, i) => [esc(t(`Ổ ${i + 1}: `, `Disk ${i + 1}: `) + x.label + (has(x.size_gb) ? ', ' + App.gb(x.size_gb) : '')), HEALTH[x.health] ? t(...HEALTH[x.health]) : t('chưa đo được', 'not known')]), ' dl') : ''; };
const PART = {
  phone: s => `<p class="dim">${t('Ứng dụng Immich trên điện thoại gửi ảnh mới về máy này.', 'The Immich app on your phone sends new photos to this server.')}</p>${kv([[t('Điện thoại', 'Phones'), T(App.part('phone').fact)], [t('Địa chỉ Immich', 'Immich address'), link('immich') || '']])}<div class="acts"><button type="button" class="btn line" data-a="go:settings">${t('Thêm điện thoại', 'Add a phone')}</button></div>`,
  net: s => `<p class="dim">${t('Tailscale là đường riêng giữa điện thoại và máy. Không mở cổng nào ra Internet.', 'Tailscale is a private connection between your phone and the server. Nothing is open to the internet.')}</p>${kv([[t('Điện thoại', 'Phones'), T(App.part('phone').fact)], [t('Địa chỉ Immich', 'Immich address'), link('immich') || '']])}<div class="acts"><button type="button" class="btn line" data-a="go:settings">${t('Thiết lập truy cập từ xa', 'Remote access settings')}</button></div>`,
  immich: s => { const i = s.immich || {}; return kv([[t('Phiên bản', 'Version'), i.version], [t('Ảnh và video', 'Photos and videos'), has(i.assets) ? n0(i.assets) : ''], [t('Dịch vụ đang chạy', 'Services running'), has(i.running) && has(i.required) ? t(`${i.running} trên ${i.required}`, `${i.running} of ${i.required}`) : ''], S.tech && [t('Cổng', 'Port'), i.port]]) + (link('immich') ? `<div class="acts"><a class="btn" href="${esc(link('immich'))}" target="_blank" rel="noopener noreferrer">${t('Mở Immich', 'Open Immich')}${ic('open', 18)}</a><button type="button" class="btn line" data-a="go:update">${t('Xem bản cập nhật', 'View updates')}</button></div>` : ''); },
  disk: s => { const m = s.metrics || {}, free = m.disk_free_gb, total = m.disk_total_gb, low = !has(free) ? '' : free < 5 ? 'st-bad' : free < 20 ? 'st-warn' : ''; return `<div class="i-disk ${low}">${scale(has(free) ? free : null, has(total) ? total : 0, has(total) && total > 20 ? `<i class="need" data-x="${pct(20, total)}"></i>` : '')}<p class="ends"><span>${t('Vạch vàng: cần ít nhất 20 GB', 'Amber mark: 20 GB minimum')}</span></p></div>` + App.trend('disk') + kv([[t('Đang dùng', 'Used'), has(free) && has(total) ? App.gb(total - free) : ''], [t('Tổng dung lượng', 'Total size'), has(total) ? App.gb(+total) : '']]) + drives(s); },
  backup: s => { const b = s.backup || {}, m = s.metrics || {}; return kv([[t('Ổ sao lưu', 'Backup disk'), b.disk_label || (b.enabled ? '' : t('chưa chọn', 'not chosen'))], [t('Lần tốt gần nhất', 'Last good backup'), b.last_ok_at ? when(b.last_ok_at) : t('chưa có', 'none yet')], b.enabled && [t('Lần tới', 'Next'), when(b.next_at)], b.enabled && [t('Còn trống', 'Free'), has(m.backup_free_gb) ? App.gb(+m.backup_free_gb) : '']]) + `<div class="acts"><button type="button" class="btn line" data-a="go:backup">${t('Mở trang Sao lưu', 'Go to Backup')}</button></div>`; },
  system: s => { const m = s.metrics || {}, h = s.host || {}, d = has(h.uptime_s) ? Math.floor(h.uptime_s / 86400) : null;
    return `<ul class="gauges">${gauge('i-temp', t('Nhiệt độ', 'Temperature'), has(m.temp_c) ? n0(m.temp_c) : null, '°C', m.temp_c, 100)}${gauge('i-cpu', 'CPU', has(m.cpu_pct) ? n0(m.cpu_pct) : null, '%', m.cpu_pct, 100)}${gauge('i-ram', 'RAM', has(m.ram_used_gb) ? App.num(m.ram_used_gb, 1) + (has(m.ram_total_gb) ? ' / ' + n0(m.ram_total_gb) : '') : null, 'GB', m.ram_used_gb, m.ram_total_gb)}</ul>`
      + App.trend('cpu') + kv([[t('Chạy liên tục', 'Uptime'), d == null ? '' : d ? t(`${d} ngày`, `${d} days`) : t('chưa tới 1 ngày', 'less than a day')], [t('Tên trên mạng', 'Network name'), h.name], [t('Hệ điều hành', 'Operating system'), h.os]]) + shortcuts(); },
};
function partPanel(p) {
  const st = Scene.state(p);
  return `<section class="pp">${st === 'ok' ? '' : `<h2>${st === 'off' ? t('Phần này chưa dùng', 'Not in use') : st === 'unknown' ? t('Chưa đo được phần này', 'This couldn\'t be checked') : t('Phần này nên xem lại', 'This needs attention')}</h2>`}${PART[p](S.status)}</section>${notes(p)}`;
}
/* A security fix that no problem in the list speaks for. */
function security() {
  const p = patches(); if (App.busy() || !p.length || App.issues().some(x => x.security)) return '';
  return `<ul class="menu"><li><button type="button" id="sec" class="mrow" data-a="go:update">${ic('shield', 26, 'l-warn')}<span><b>${t('Cài bản vá bảo mật', 'Install the security update')}</b><span>${esc(p.map(u => `${UP[u.id] || u.id} ${u.available}`).join(', '))}</span></span>${ic('right', 20)}</button></li></ul>`;
}
/* The pages, always within reach, and three live values of the machine beside them. */
const PAGES = [['home', 'gauge', ['Tổng quan', 'Overview']], ['backup', 'backup', ['Sao lưu', 'Backup']], ['update', 'update', ['Cập nhật', 'Updates']], ['log', 'log', ['Nhật ký', 'Activity']], ['settings', 'settings', ['Thiết lập', 'Settings']]];
App.region('dock', () => {
  if (!paired() || !S.status || !installed()) return '';
  const m = App.unknown() ? {} : S.status.metrics || {}, sec = patches().length ? `<u class="mk"></u><span class="sr">, ${t('có bản vá bảo mật', 'security update available')}</span>` : '';
  const v = (name, x) => x == null ? '' : `<span>${name}<b>${x}</b></span>`;
  return `<ul>${PAGES.map(([id, i, n]) => `<li><button type="button" class="dk" id="nav-${id}" data-a="nav:${id}" ${S.view === id ? 'aria-current="page"' : ''}>${ic(i, 22)}<span>${t(...n)}</span>${id === 'update' ? sec : ''}</button></li>`).join('')}</ul>
${S.view === 'home' && !S.sel && !S.open ? '' : `<div class="vit" aria-hidden="true">${v('CPU', has(m.cpu_pct) ? n0(m.cpu_pct) + '%' : null)}${v('RAM', has(m.ram_used_gb) && has(m.ram_total_gb) ? n0(m.ram_used_gb / m.ram_total_gb * 100) + '%' : null)}${v(t('Nhiệt độ', 'Temp'), has(m.temp_c) ? n0(m.temp_c) + ' °C' : null)}</div>`}`;
});
/* Pressing the page that is open closes whatever was opened inside it. */
App.on('nav', v => { if (S.view === v && v === 'home') { S.open = null; App.select(null); } else App.go(v); });

App.view('home', {
  title: () => t('Máy ở nhà', 'Home server'),
  get wide() { const v = guestView(); return !!(v && v.wide); },
  get part() { const v = guestView(); return (v && v.part) || null; },
  render() {
    const g = guestView(); if (g) return g.render();
    if (!S.status) return `<section><h2>${S.offline ? t('Chưa kết nối được', 'No connection') : t('Đang đo', 'Checking')}</h2><p class="dim">${S.offline ? t('Kiểm tra máy chủ đang bật và đường kết nối còn mở. Trang tự thử lại.', 'Make sure the server is on and you\'re connected. This page keeps trying.') : t('Mất vài giây.', 'This takes a few seconds.')}</p></section>`;
    /* Work goes on at the server while this page is cut off, so its progress stays on screen. */
    if (App.unknown() && App.busy() && App.panelIssues) return App.panelIssues() + (App.offlineHTML ? App.offlineHTML() : '') + App.dash();
    const problems = App.issues().filter(i => i.severity !== 'info'), p = PART[S.sel] ? S.sel : null;
    if (App.unknown() && App.panelOffline) return App.panelOffline() + (p || S.open ? '' : App.dash());
    if (App.unknown() && !problems.length) return `<section><h2>${t('Chưa có số đo mới', 'No recent check')}</h2><p class="dim">${t('Immich có thể vẫn chạy bình thường. Trang này chỉ không đo được, nên không kết luận.', 'Immich may be running fine. This page just can\'t tell right now.')}</p></section>${notes()}${shortcuts()}`;
    if (App.issueDetail && App.issueDetail()) return App.issueDetail() + (S.sel === 'disk' ? drives(S.status) : '');
    if (p) return (problems.some(i => i.part === p) ? App.issueRows(problems.filter(i => i.part === p)) : '') + partPanel(p);
    return (App.panelIssues && (problems.length || S.job) ? App.panelIssues() : '') + security() + App.dash() + notes();
  },
  mounted(el) { const g = guestView(); if (g && g.mounted) g.mounted(el); },
});

/* ---------- going into a detail and back ---------- */
const narrow = matchMedia('(max-width:1099.98px)'), still = matchMedia('(prefers-reduced-motion:reduce)');
let at = null, from = null, top = 0;
App.onRender(() => {
  const root = document.documentElement, g = S.view === 'home' && guest() ? guest() : ''; if (root.dataset.guest !== g) root.dataset.guest = g;
  const deep = S.view !== 'home' || (!g && !!(S.sel || (S.open && S.open !== '@job'))), key = S.view + '|' + (deep ? S.sel + '|' + (S.open || '') : ''), page = App.$('#page');
  if (root.dataset.deep !== (deep ? '1' : '')) root.dataset.deep = deep ? '1' : '';
  if (at === key) return;
  const first = at == null, was = at; at = key; if (first) return;
  /* The list comes back where it was left, with the focus on the line that was opened. */
  if (deep) { if (was === 'home|') top = narrow.matches ? last.y : last.p; if (narrow.matches) scrollTo(0, 0); else page.scrollTop = 0; const b = document.querySelector('#head .back'); if (b && !document.getElementById('iss-h')) b.focus({ preventScroll: true }); }
  else { if (narrow.matches) scrollTo(0, S.open === '@job' ? 0 : top); else page.scrollTop = S.open === '@job' ? 0 : top; const e = from && document.getElementById(from); if (e && S.open !== '@job') e.focus({ preventScroll: true }); from = null; }
  if (!still.matches && page.animate) for (const e of [page, App.$('#head')]) e.animate([{ opacity: 0, transform: `translateX(${deep ? 14 : -14}px)` }, { opacity: 1, transform: 'none' }], { duration: 220, easing: 'cubic-bezier(.2,.8,.2,1)' });
});
/* ---------- the Back button of the browser ---------- */
/* Pages have an address of their own. What opens inside a page (a part, a problem, a group of settings) gets an entry in the
   history too, so Back closes it instead of leaving the page. */
const spot = () => {
  const v = App.views[S.view] || {}, home = S.view === 'home';
  if (home && guest()) return null;
  const x = { view: S.view, sel: home ? S.sel : null, open: S.open && S.open !== '@job' ? S.open : null, sub: v.sub ? v.sub() : null };
  return x.sel || x.open || x.sub ? x : null;
};
history.scrollRestoration = 'manual';                        // the page puts the list back itself
let inside = null, leaving = false, fromList = false, place = null;
App.onRender(() => {
  const now = spot(), mine = history.state && history.state.izz;
  if (place !== S.view) { fromList = place === 'home' && !inside; place = S.view; inside = now; if (now && !mine) history.pushState({ izz: now }, ''); return; }
  if (now && !inside) { if (!mine) history.pushState({ izz: now }, ''); else history.replaceState({ izz: now }, ''); }
  else if (now && JSON.stringify(now) !== JSON.stringify(inside)) history.replaceState({ izz: now }, '');
  else if (!now && inside && mine) { leaving = true; history.back(); }
  inside = now;
});
addEventListener('popstate', ev => {
  if (leaving) { leaving = false; return; }
  const to = ev.state && ev.state.izz;
  setTimeout(() => {                                   // a change of page comes first and starts from an empty state
    if (to && to.view === S.view) { S.open = to.open; if (S.view === 'home') S.sel = to.sel; const v = App.views[S.view]; if (v.enter) v.enter(to.sub); inside = spot(); }
    else if (inside) { inside = null; if (S.open !== '@job') S.open = null; if (S.view === 'home') S.sel = null; const v = App.views[S.view]; if (v.enter) v.enter(null); }
    App.render();
  });
});
App.on('up', () => { if (fromList && !inside) history.back(); else App.go('home'); });

/* The place in the list is remembered before the page changes, because the redraw may shorten it. */
const last = { y: 0, p: 0 };
document.addEventListener('click', ev => { const e = ev.target.closest('[data-a]'); if (!e || document.documentElement.dataset.deep) return; last.y = scrollY; last.p = App.$('#page').scrollTop; from = e.id || null; }, true);
narrow.addEventListener('change', () => App.render());
})();

/* The instruments of the overview: one large curve to read by finger, pointer or keyboard, three dials, the nights, and a way into every part. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic, Scene = App.scene, { has, n0, link } = App.o;
const D = { metric: 'disk', range: 30, at: null, hover: null };          // at: the point being read by keyboard, hover: by pointer
const DAY = 86400, LOW = 20, none = () => t('chưa đo được', 'unknown');

/* ---------- the curve ---------- */
const METRIC = {
  disk: { name: () => t('Chỗ trống', 'Free space'), val: v => App.gb(v), top: v => nice(Math.max(40, v * 1.12)), now: () => (S.status.metrics || {}).disk_free_gb,
    of: () => { const x = (S.status.metrics || {}).disk_total_gb; return has(x) ? t(`trống trên ${App.gb(+x)}`, `free of ${App.gb(+x)}`) : t('còn trống', 'free'); } },
  cpu: { name: () => 'CPU', val: v => n0(v) + '%', top: v => Math.min(100, Math.max(20, Math.ceil(v * 1.1 / 20) * 20)), now: () => (S.status.metrics || {}).cpu_pct, of: () => t('đang dùng', 'in use') },
};
const RANGES = [[1, ['24 giờ', '24 hours']], [7, ['7 ngày', '7 days']], [30, ['30 ngày', '30 days']]];
function nice(v) { const p = 10 ** Math.floor(Math.log10(v)); return [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].find(k => k * p >= v) * p; }
/* The measurements of the range, averaged into at most 180 points: a month has thousands. */
function points(metric, range) {
  const all = ((S.history && S.history[metric]) || []).filter(p => has(p[0]) && has(p[1])); if (!all.length) return [];
  const end = +all[all.length - 1][0], from = end - range * DAY, w = Math.max(1, range * DAY / 180), out = [];
  let k = null, n = 0, a = 0, b = 0;
  for (const p of all) { if (p[0] < from) continue; const i = Math.floor((p[0] - from) / w); if (i !== k) { if (n) out.push([a / n, b / n]); k = i; n = a = b = 0; } n++; a += +p[0]; b += +p[1]; }
  if (n) out.push([a / n, b / n]);
  return out;
}
/* Where the free space is heading: a straight line through the last 30 days. Said only when a week or more was measured. */
function heading() {
  const p = points('disk', 30), n = p.length; if (n < 8 || p[n - 1][0] - p[0][0] < 7 * DAY) return null;
  const mx = p.reduce((s, x) => s + x[0], 0) / n, my = p.reduce((s, x) => s + x[1], 0) / n, slope = p.reduce((s, x) => s + (x[0] - mx) * (x[1] - my), 0) / p.reduce((s, x) => s + (x[0] - mx) ** 2, 0) * DAY;
  const free = METRIC.disk.now(); if (!has(free) || !Number.isFinite(slope)) return null;
  return { slope, days: slope < -.02 && free > LOW ? (free - LOW) / -slope : null };
}
const span = d => d > 1095 ? t('hơn 3 năm', 'more than 3 years') : d >= 60 ? t(`khoảng ${n0(d / 30.4)} tháng`, `about ${n0(d / 30.4)} months`) : d >= 2 ? t(`khoảng ${n0(d)} ngày`, `about ${n0(d)} days`) : t('chưa tới 2 ngày', 'less than 2 days');
function note(metric, p) {
  if (metric === 'cpu') { const v = p.map(x => x[1]); return t(`Trung bình ${n0(v.reduce((a, b) => a + b, 0) / v.length)}%, cao nhất ${n0(Math.max(...v))}%`, `Average ${n0(v.reduce((a, b) => a + b, 0) / v.length)}%, peak ${n0(Math.max(...v))}%`); }
  const h = heading(); if (!h || METRIC.disk.now() <= LOW) return '';
  return h.days == null ? t('Không giảm trong 30 ngày qua', 'Not shrinking over the last 30 days') : t(`Theo đà này, còn đủ chỗ ${span(h.days)} nữa`, `At this rate there's room for ${span(h.days)}`);
}
const stamp = e => D.range === 1 ? App.clock(e) : `${App.clock(e)}, ${App.date(e)}`;
const level = v => v < 5 ? 'st-bad' : v < LOW ? 'st-warn' : '';
let shown = null;                                                         // what the plot on screen was drawn from, for reading it

/* fixed: the part that it belongs to asks for one measure; the overview lets the reader choose. */
App.trend = fixed => {
  const id = fixed || D.metric, M = METRIC[id], p = points(id, D.range), now = M.now(); if (fixed && p.length < 2) { shown = null; return ''; }
  const tabs = fixed ? `<h3>${t('Theo thời gian', 'Over time')}</h3>` : `<div class="tr-tabs" role="group" aria-label="${t('Chọn số đo', 'Choose a measure')}">${Object.keys(METRIC).map(k => `<button type="button" id="tr-m-${k}" data-a="metric:${k}" aria-pressed="${k === id}">${METRIC[k].name()}</button>`).join('')}</div>`;
  const seg = `<div class="tr-seg" role="group" aria-label="${t('Khoảng thời gian', 'Time range')}">${RANGES.map(([d, n]) => `<button type="button" id="tr-r-${d}" data-a="range:${d}" aria-pressed="${d === D.range}">${t(...n)}</button>`).join('')}</div>`;
  const big = `<p class="tr-big" data-now="${esc(has(now) ? M.val(+now) : '')}" data-of="${esc(has(now) ? M.of() : none())}"><b></b><span></span></p>`;
  let plot;
  if (p.length < 2) { shown = null; plot = `<p class="tr-none">${t('Chưa đủ số đo để vẽ. Biểu đồ hiện dần sau vài giờ.', 'Not enough measurements yet. The curve appears after a few hours.')}</p>`; }
  else {
    const h = id === 'disk' && D.range === 30 ? heading() : null, ahead = h && h.days != null, t0 = p[0][0], t1 = p[p.length - 1][0], w = ahead ? 860 : 1000;
    const top = M.top(Math.max(...p.map(x => x[1]))), X = e => (e - t0) / (t1 - t0 || 1) * w, Y = v => 300 - Math.max(0, Math.min(1, v / top)) * 300, d = p.map(x => X(x[0]).toFixed(1) + ' ' + Y(x[1]).toFixed(1)).join('L');
    const last = p[p.length - 1][1], days = (t1 - t0) / DAY * 140 / 860, lines = [top / 2, top];
    shown = { id, p, w, X, Y };
    plot = `<div class="tr-plot" id="trend" tabindex="0" role="slider" aria-label="${esc(t('Đọc từng thời điểm: ', 'Read any moment: ') + M.name())}" aria-valuemin="1" aria-valuemax="${p.length}">
<svg viewBox="0 0 1000 300" preserveAspectRatio="none" aria-hidden="true"><defs><linearGradient id="tr-g" x1="0" x2="0" y1="0" y2="1"><stop offset="0" stop-color="currentColor" stop-opacity=".28"/><stop offset="1" stop-color="currentColor" stop-opacity="0"/></linearGradient></defs>
<path class="tr-grid" d="${lines.map(v => `M0 ${Y(v).toFixed(1)}H1000`).join('')}"/><path class="tr-area" d="M0 300L${d}L${w} 300Z"/>${id === 'disk' ? `<path class="tr-low" d="M0 ${Y(LOW).toFixed(1)}H1000"/>` : ''}<path class="tr-line" d="M${d}"/>${ahead ? `<path class="tr-next" d="M${w} ${Y(last).toFixed(1)}L1000 ${Y(last + h.slope * days).toFixed(1)}"/>` : ''}</svg>
${lines.map(v => `<span class="tr-y" data-y="${(Y(v) / 3).toFixed(2)}">${esc(id === 'disk' ? n0(v) + ' GB' : M.val(v))}</span>`).join('')}${id === 'disk' ? `<span class="tr-y low" data-y="${(Y(LOW) / 3).toFixed(2)}">${t('tối thiểu 20 GB', '20 GB minimum')}</span>` : ''}
<i class="tr-cur"></i><i class="tr-dot"></i></div>
<p class="ends" aria-hidden="true"><span>${esc(stamp(t0))}</span><span>${ahead ? t('dự đoán', 'forecast') : t('bây giờ', 'now')}</span></p>`;
  }
  const n = p.length > 1 ? note(id, p) : '';
  return `<section class="tr ${id === 'disk' && has(now) ? level(+now) : ''}" data-m="${id}"><div class="tr-top">${tabs}${seg}</div>${fixed ? '<p class="tr-big small" data-now="" data-of=""><b></b><span></span></p>' : big}${n ? `<p class="tr-note">${esc(n)}</p>` : fixed ? '' : '<p class="tr-note"></p>'}${plot}</section>`;
};
/* Reading one moment: the large number changes, a line stands at that moment, nothing is drawn again. */
function read() {
  const box = App.$('#trend'), out = document.querySelector('.tr-big'); if (!out) return;
  const i = !box || !shown ? null : D.hover != null ? D.hover : D.at != null && document.activeElement === box ? D.at : null, p = i == null ? null : shown.p[Math.min(i, shown.p.length - 1)], M = shown && METRIC[shown.id];
  const set = (e, v) => { if (e.textContent !== v) e.textContent = v; };
  set(out.children[0], p ? M.val(p[1]) : out.dataset.now); set(out.children[1], p ? stamp(p[0]) : out.dataset.of);
  if (!box) return;
  if (box.classList.contains('on') !== !!p) box.classList.toggle('on', !!p);
  const q = p || shown.p[shown.p.length - 1], x = (shown.X(q[0]) / 10).toFixed(2) + '%', y = (shown.Y(q[1]) / 3).toFixed(2) + '%', cur = box.querySelector('.tr-cur'), dot = box.querySelector('.tr-dot');
  for (const [e, k, v] of [[cur, 'left', x], [dot, 'left', x], [dot, 'top', y]]) if (e.style[k] !== v) e.style[k] = v;
  const at = String((D.at == null ? shown.p.length - 1 : Math.min(D.at, shown.p.length - 1)) + 1), v = shown.p[at - 1], text = `${METRIC[shown.id].val(v[1])}, ${stamp(v[0])}`;
  if (box.getAttribute('aria-valuenow') !== at) box.setAttribute('aria-valuenow', at);
  if (box.getAttribute('aria-valuetext') !== text) box.setAttribute('aria-valuetext', text);
}
function under(ev) {
  const r = App.$('#trend').getBoundingClientRect(), x = (ev.clientX - r.left) / r.width * 1000; let best = 0;
  shown.p.forEach((p, i) => { if (Math.abs(shown.X(p[0]) - x) < Math.abs(shown.X(shown.p[best][0]) - x)) best = i; });
  return best;
}
for (const type of ['pointermove', 'pointerdown']) document.addEventListener(type, ev => {
  const on = shown && ev.target.closest && ev.target.closest('#trend'), k = on ? under(ev) : null; if (k !== D.hover) { D.hover = k; read(); }
});
document.addEventListener('pointerout', ev => { if (ev.pointerType === 'mouse' && D.hover != null && !(ev.relatedTarget && ev.relatedTarget.closest && ev.relatedTarget.closest('#trend'))) { D.hover = null; read(); } });
document.addEventListener('focusin', ev => { if (ev.target.id === 'trend' && shown) { if (D.at == null) D.at = shown.p.length - 1; read(); } });
document.addEventListener('focusout', ev => { if (ev.target.id === 'trend') setTimeout(read); });
document.addEventListener('keydown', ev => {
  if (ev.target.id !== 'trend' || !shown) return;
  const last = shown.p.length - 1, at = D.at == null ? last : Math.min(D.at, last), to = { ArrowLeft: at - 1, ArrowDown: at - 1, ArrowRight: at + 1, ArrowUp: at + 1, PageDown: at - 12, PageUp: at + 12, Home: 0, End: last }[ev.key];
  if (to == null) return; ev.preventDefault(); D.at = Math.max(0, Math.min(last, to)); D.hover = null; read();
});
const reset = () => { D.at = D.hover = null; App.render(); };
App.on('metric', m => { if (METRIC[m]) { D.metric = m; reset(); } });
App.on('range', r => { D.range = +r; reset(); });

/* ---------- dials ---------- */
/* Three quarters of a circle. Without a value there is no arc and no number: a dial at zero would be a lie. */
const ARC = 'M20.300 79.700A42 42 0 1 1 79.700 79.700';
const dial = (id, name, val, unit, part, a) => `<li><button type="button" class="dial" id="dial-${id}" data-a="${a}" aria-label="${esc(`${name}: ${val == null ? none() : val + unit}`)}"><svg viewBox="0 0 100 90" aria-hidden="true"><path class="d-bg" d="${ARC}"/>${val == null ? '' : `<path class="d-on" d="${ARC}" pathLength="100" stroke-dasharray="${Math.max(1.5, Math.min(100, part)).toFixed(1)} 200"/>`}</svg><b class="${val == null ? 'no' : ''}">${val == null ? '?' : val}<small>${val == null ? '' : unit}</small></b><span>${name}</span></button></li>`;
function server(lost) {
  const m = lost ? {} : S.status.metrics || {}, h = S.status.host || {}, d = !lost && has(h.uptime_s) ? Math.floor(h.uptime_s / DAY) : null, st = Scene.state('system');
  const ram = has(m.ram_used_gb) && has(m.ram_total_gb) && m.ram_total_gb > 0 ? m.ram_used_gb / m.ram_total_gb * 100 : null;
  return `<section class="d-srv">${head('system', t('Máy chủ', 'Server'), lost ? none() : d == null ? '' : d ? t(`Chạy liên tục ${d} ngày`, `Up ${d} days`) : t('Mới khởi động hôm nay', 'Started today'), 'part:system', st)}
<ul class="dials">${dial('cpu', 'CPU', has(m.cpu_pct) ? n0(m.cpu_pct) : null, '%', m.cpu_pct, 'metric:cpu')}${dial('ram', 'RAM', ram == null ? null : n0(ram), '%', ram, 'part:system')}${dial('temp', t('Nhiệt độ', 'Temperature'), has(m.temp_c) ? n0(m.temp_c) : null, '°', m.temp_c, 'part:system')}</ul></section>`;
}

/* ---------- the parts ---------- */
const tone = st => st === 'bad' ? 'st-bad' : st === 'warn' ? 'st-warn' : '', up = s => s ? s.charAt(0).toUpperCase() + s.slice(1) : '';
const head = (id, name, sub, a, st) => `<button type="button" class="d-h" id="row-${id}" data-a="${a}"><span><b>${name}</b>${sub ? `<span class="${tone(st)}">${esc(up(sub))}</span>` : ''}</span>${ic('right', 18)}</button>`;
function backup(lost) {
  const b = S.status.backup || {}, m = S.status.metrics || {}, st = lost ? '' : Scene.state('backup'), left = b.next_at && S.status.measured_at ? b.next_at - S.status.measured_at : null;
  const sub = lost ? none() : !b.enabled ? t('Chưa bật. Hỏng ổ chính là mất ảnh.', 'Off. If the main disk fails, your photos are gone.') : App.issueOfPart('backup') ? T(App.part('backup').fact) : b.last_ok_at ? t(`Xong lúc ${App.clock(b.last_ok_at)} ${App.date(b.last_ok_at)}`, `Done at ${App.clock(b.last_ok_at)} ${App.date(b.last_ok_at)}`) : t('Chưa có bản nào', 'None yet');
  const next = lost || !b.enabled ? '' : [left > 0 && t(`Lần tới sau ${left >= 7200 ? n0(left / 3600) + ' giờ' : Math.max(1, Math.round(left / 60)) + ' phút'}`, `Next in ${left >= 7200 ? n0(left / 3600) + ' hours' : Math.max(1, Math.round(left / 60)) + ' min'}`), has(m.backup_free_gb) && t(`ổ sao lưu còn ${App.gb(+m.backup_free_gb)}`, `${App.gb(+m.backup_free_gb)} free on the backup disk`)].filter(Boolean).join(', ');
  return `<section class="d-bk">${head('backup', t('Sao lưu', 'Backup'), sub, 'go:backup', st)}${lost ? '' : (b.enabled ? App.nightsHTML() : `<div class="acts"><button type="button" class="btn line" id="bk-on" data-a="go:backup">${t('Chọn ổ sao lưu', 'Choose a backup disk')}</button></div>`)}${next ? `<p class="d-foot">${esc(up(next))}</p>` : ''}</section>`;
}
const HEALTH = { ok: '', warn: 'st-warn', bad: 'st-bad' };
function tiles(lost) {
  const s = S.status, im = s.immich || {}, m = s.metrics || {}, net = App.part('net').state, ph = T(App.part('phone').fact), st = p => lost ? '' : Scene.state(p), q = lost ? none() : null;
  const down = st('immich') === 'bad', dr = lost || !Array.isArray(s.drives) ? [] : s.drives;
  const phones = ph.replace(/^(\d+) máy nối$/, '$1 điện thoại').replace(/^(\d+) (linked|connected)$/, (_, n) => n + (n === '1' ? ' phone' : ' phones'));
  const tile = (id, name, big, sub, a, more = '') => `<li><button type="button" class="tile" id="row-${id}" data-a="${a}"><span class="t-n">${name}${ic('right', 18)}</span><b class="${tone(st(id))}">${esc(up(big))}</b>${sub ? `<span class="t-s">${esc(up(sub))}</span>` : ''}${more}</button></li>`;
  const run = !lost && has(im.running) && has(im.required) && im.required > 0 && im.required <= 8 ? `<span class="t-dots" aria-hidden="true">${Array.from({ length: im.required }, (_, i) => `<i class="${i < im.running ? 'on' : ''}"></i>`).join('')}</span>` : '';
  return `<ul class="tiles">${tile('immich', t('Ảnh và video', 'Photos and videos'), q || (down ? 'Immich ' + T(App.part('immich').fact) : has(im.assets) ? n0(im.assets) : none()), lost ? '' : [im.version && 'Immich ' + im.version, has(im.running) && has(im.required) && t(`${im.running} trên ${im.required} dịch vụ chạy`, `${im.running} of ${im.required} services`)].filter(Boolean).join(', '), 'part:immich', run)}
${tile('disk', t('Ổ đĩa', 'Disks'), q || (has(m.disk_free_gb) ? t(`Còn ${App.gb(+m.disk_free_gb)}`, `${App.gb(+m.disk_free_gb)} free`) : none()), '', 'part:disk', dr.length ? `<span class="t-dr">${dr.slice(0, 3).map(x => `<span><i class="${HEALTH[x.state] != null ? x.state : 'un'}"></i>${esc(x.label)}${has(x.size_gb) ? ' ' + esc(App.gb(+x.size_gb)) : ''}</span>`).join('')}${dr.length > 3 ? `<span>${t(`và ${dr.length - 3} ổ nữa`, `and ${dr.length - 3} more`)}</span>` : ''}</span>` : '')}
${tile('net', t('Truy cập từ xa', 'Remote access'), q || (net === 'off' ? t('Chưa bật', 'Off') : 'Tailscale ' + T(App.part('net').fact)), lost || net === 'off' ? '' : net === 'ok' ? phones : '', 'part:net')}</ul>`;
}
App.dash = () => { const lost = App.unknown(); return `<div class="dash">${lost ? '' : App.trend()}${server(lost)}${backup(lost)}${tiles(lost)}</div>`; };

App.onRender(() => {
  if (!App.$('#trend')) shown = App.$('.tr') ? shown : null;
  for (const e of document.querySelectorAll('#page [data-y]')) if (e._y !== e.dataset.y) { e._y = e.dataset.y; e.style.top = e._y + '%'; }
  read();
});
})();

/* Problems: the list in root-cause order, one problem in detail, and in plain words what each repair does.
   App.s.open holds the code of the problem being read, or "@job" while the running job is being read. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic;

/* What a button does and what it leaves alone. Shown before anything starts; keep it as true as docs/CONTRACT.md section 3. */
const DO = {
  'docker.start': () => [t('Bật lại Docker, phần mềm nền mà Immich cần để chạy.', 'Restarts Docker, the software that runs Immich.'), t('Ảnh và phiên bản Immich.', 'Your photos and the Immich version.')],
  'immich.start': () => [t('Khởi động các dịch vụ đang thiếu, đúng phiên bản đang dùng.', 'Starts the stopped Immich services. The version stays the same.'), t('Ảnh và phiên bản Immich. Không cập nhật gì.', 'Your photos and the Immich version. Nothing is updated.')],
  'immich.repair': () => [t('Tạo lại các dịch vụ của Immich, đúng phiên bản đang dùng, và tải image còn thiếu. Nếu lần cập nhật trước còn dở thì dùng phiên bản của lần cập nhật đó, và database có thể được chuyển đổi, không quay lại được.', 'Recreates the Immich services and downloads missing images. The version stays the same. If an earlier update didn\'t finish, it uses the version of that update, and the database may be converted, which can\'t be undone.'), t('Tệp ảnh gốc và bản sao lưu.', 'Your original photo files and your backups.')],
  'disk.clean': () => [t('Xoá image Docker không dùng, rút nhật ký hệ thống còn khoảng 500 MB và xoá bộ đệm gói cài đặt (apt).', 'Removes unused Docker images, trims the system logs to about 500 MB and empties the package cache (apt).'), t('Ảnh, video, database và bản sao lưu.', 'Your photos, videos, database and backups.')],
  'data.mount': () => [t('Dừng Immich, gắn đúng ổ chứa ảnh, rồi chạy lại.', 'Stops Immich, reconnects the right photo disk, then starts Immich again.'), t('Tệp trên ổ. Không định dạng, không di chuyển gì.', 'The files on the disk. Nothing is formatted or moved.')],
  'backup.run': () => [t('Chép database, ảnh mới và cấu hình sang ổ sao lưu. Xoá các bộ sao lưu quá hạn, luôn giữ những bộ tốt mới nhất.', 'Copies the database, new photos and settings to the backup disk. Deletes expired backups, but always keeps the latest good ones.'), t('Ảnh gốc, chỉ đọc.', 'Your original photos. They are only read.')],
  'backup.mount': () => [t('Tìm và gắn lại đúng ổ sao lưu đã đăng ký.', 'Finds and reconnects your backup disk.'), t('Các ổ khác. Không định dạng ổ nào.', 'Your other disks. Nothing is formatted.')],
  'backup.timer': () => [t('Bật lại lịch sao lưu mỗi đêm. Nếu đã lỡ một đêm, máy có thể sao lưu bù ngay.', 'Turns nightly backups back on. If a night was missed, a backup may start right away.'), t('Ảnh gốc, chỉ đọc.', 'Your original photos. They are only read.')],
  'backup.setup': () => [t('Sao lưu mỗi đêm vào ổ đã chọn. Nếu đang dùng ổ sao lưu khác, ổ cũ thôi được dùng.', 'Backs up every night to the chosen disk. If you use another backup disk now, it will no longer be used.'), t('Tệp đang có trên ổ mới và dữ liệu trên ổ cũ. Không định dạng ổ nào.', 'The files on the new disk and everything on the old one. No disk is formatted.')],
  'backup.verify': () => [t('Đọc lại từng tệp sao lưu và so mã băm. Tệp hỏng trên ổ sao lưu chỉ được thay khi đã chứng minh ảnh gốc còn đúng, và tệp hỏng vẫn được giữ lại.', 'Reads every backup file to make sure it\'s intact. A damaged file on the backup disk is replaced only when your original is proven good, and the damaged file is kept.'), t('Ảnh gốc và database đang dùng.', 'Your original photos and the live database.')],
  'backup.restoretest': () => [t('Nạp bản sao mới nhất vào một database tạm, đếm ảnh, đối chiếu với tệp ảnh trên ổ sao lưu, rồi xoá database tạm. Cần chỗ trống tạm thời.', 'Loads the latest backup into a temporary database, counts the photos, compares them with the photo files on the backup disk, then cleans up. Needs some free space for a while.'), t('Ảnh và database đang dùng.', 'Your photos and the live database.')],
  'system.update': () => [t('Cài các bản cập nhật đang chờ của Ubuntu, Docker hoặc Tailscale, rồi đo lại. Tệp cấu hình bạn đã sửa được giữ nguyên. Khi Docker khởi động lại, Immich ngừng khoảng một phút.', 'Installs the waiting updates for Ubuntu, Docker or Tailscale, then checks the result. Settings files you changed are kept. If Docker restarts, Immich is offline for about a minute.'), t('Ảnh, database và bản sao lưu. Không lên đời Ubuntu, không gỡ gói nào, không tự khởi động lại máy.', 'Your photos, database and backups. No new Ubuntu release, no packages removed, and the server never restarts by itself.')],
  'immich.update': () => [t('Sao lưu trước, rồi cập nhật Immich và đếm lại ảnh. Database có thể được chuyển đổi một chiều: muốn về bản cũ thì phải khôi phục bản sao lưu.', 'Makes a backup, updates Immich, then checks that every photo is still there. The database may be converted, and that only goes one way: to go back, you restore the backup.'), t('Tệp ảnh gốc.', 'Your original photo files.')],
  'immich.setup': () => [t('Cài Docker và Immich, gắn ổ đã chọn và lưu ảnh ở đó.', 'Installs Docker and Immich, connects the disk you chose and keeps your photos there.'), t('Dữ liệu đang có trên các ổ. Không định dạng ổ nào.', 'The data already on your disks. No disk is formatted.')],
  'tailscale.up': () => [t('Lấy liên kết để bạn đăng nhập Tailscale.', 'Gets you a link to sign in to Tailscale.'), t('Ảnh, database và cổng ra Internet.', 'Your photos and database. Nothing is opened to the internet.')],
  'tailscale.serve': () => [t('Tạo địa chỉ riêng có HTTPS cho Immich, chỉ thiết bị trong Tailscale của bạn mở được. Tên máy sẽ được ghi vào danh bạ chứng chỉ công khai, ai cũng xem được.', 'Creates a private, secure address for Immich that only your Tailscale devices can open. The machine\'s name goes into the public certificate log, which anyone can read.'), t('Cổng ra Internet, vẫn đóng.', 'Your router. Nothing is opened to the internet.')],
  'tool.update': () => [t('Tải bản izz-immich mới, kiểm chữ ký rồi mới đổi. Trang này khởi động lại và mất kết nối vài giây.', 'Downloads the new izz-immich and checks its signature before switching. This page restarts and disconnects for a few seconds.'), t('Immich, ảnh và database.', 'Immich, your photos and the database.')],
};
App.does = id => (Object.hasOwn(DO, id) ? DO[id]() : ['', '']);

const level = i => i.severity === 'critical' ? ['crit', i.security ? t('Cần sửa, về bảo mật', 'Security: fix now') : t('Cần sửa', 'Fix now')]
  : i.severity === 'warning' ? ['warn', i.security ? t('Nên xem, về bảo mật', 'Security: update soon') : t('Nên xem', 'Needs attention')]
  : ['info', /_UNKNOWN$/.test(i.code) ? t('Chưa đo được', 'Unknown') : t('Thông tin', 'Info')];
const dot = c => `<i class="lv-dot ${c}" aria-hidden="true">${c === 'crit' ? ic('alert', 16) : ''}</i>`;

/* ---------- order ---------- */
const causes = i => (i.blocked_by || []).filter(c => c !== i.code).map(App.issue).filter(Boolean);
/* The first cause that waits for nothing else. If the data goes round in a circle, a problem is its own cause: its button must stay reachable. */
function rootOf(i) {
  const seen = new Set([i.code]); let c = i;
  for (let n = causes(c)[0]; n; n = causes(c)[0]) { if (seen.has(n.code)) return i; seen.add(n.code); c = n; }
  return c;
}
/* Causes before what they cause; otherwise the order of the server. */
function ordered(list) {
  const out = [], done = new Set();
  const visit = i => { if (done.has(i.code)) return; done.add(i.code); causes(i).forEach(visit); if (list.includes(i)) out.push(i); };
  list.forEach(visit); return out;
}
const problems = () => ordered(App.issues().filter(i => i.severity !== 'info'));
App.problems = problems;

/* ---------- small shared pieces ---------- */
App.cmd = (command, id) => `<div class="cmdbox"><code>${esc(command)}</code><button type="button" ${id ? `id="${id}"` : ''} data-a="copy" data-copy="${esc(command)}" aria-label="${esc(t('Chép lệnh ', 'Copy ') + command)}">${ic('copy', 18)}${t('Chép', 'Copy')}</button></div>`;
/* One look for every button that starts work. While its plan is being fetched it says so. */
App.startBtn = ({ id, act, args = {}, label, kind = '' }) => `<button type="button" class="btn ${kind}" id="${esc(id)}" data-a="start:${esc(act)}" data-args="${esc(JSON.stringify(args || {}))}" ${App.starting === id ? 'aria-busy="true"' : ''}>${App.starting === id ? t('Đang chuẩn bị', 'Preparing') : esc(label)}</button>`;

/* One line per problem. It is named after what will be done about it; the problem itself stands below. */
const ICON = { phone: 'phone', net: 'net', immich: 'immich', disk: 'disk', backup: 'backup' };
function row(i, dep, named) {
  const [c, word] = level(i), going = App.busy() && i.action && S.job.job.action === i.action.id, act = !named && i.action && T(i.action.label);
  const sub = esc(act ? T(i.title) : T(i.summary)).replace(/\.$/, '');
  return `<button type="button" class="mrow iss-row" id="iss-${esc(i.code)}" data-a="issue:${esc(i.code)}">${going ? ic('spin', 26, 'turn') : ic(ICON[i.part] || 'system', 26, 'l-' + c)}<span class="iss-tx"><b>${esc(act || T(i.title))}</b><span><em class="${c}">${going ? t('Đang sửa', 'Being fixed') : word}</em>${sub ? '. ' + sub : ''}</span>${dep ? `<span class="sr">${t('Làm sau mục phía trên', 'Do this after the one above')}</span>` : ''}</span>${ic('right', 20)}</button>`;
}
/* The one repair to do now: what is wrong, what the button does, what it leaves alone. */
function hero(i) {
  const [c, word] = level(i), a = i.action, [does, safe] = a ? App.does(a.id) : ['', ''], text = does ? `${does} ${t('Không động tới: ', 'Not touched: ')}${safe.charAt(0).toLowerCase() + safe.slice(1)}` : esc(T(i.summary));
  return `<section class="hero"><button type="button" class="hero-t" id="iss-${esc(i.code)}" data-a="issue:${esc(i.code)}"><em class="${c}">${word}</em><span><b>${esc(T(i.title))}</b>${ic('right', 20)}</span></button><p>${text}</p>
${a ? App.startBtn({ id: 'fix-' + i.code, act: a.id, args: a.args, label: T(a.label), kind: 'big ' + (i.severity === 'critical' ? 'fix' : '') }) : `<button type="button" class="btn big" data-a="issue:${esc(i.code)}">${t('Xem cách sửa', 'See how to fix it')}</button>`}</section>`;
}
/* What a cause brings with it hangs under it on one line. */
App.issueRows = (list, named = true) => {
  const all = ordered(list), g = [];
  for (const i of all) { const r = rootOf(i), h = r !== i && g.find(x => x.root === r); if (h) h.deps.push(i); else g.push({ root: i, deps: [] }); }
  return `<ol class="iss">${g.map(x => `<li>${row(x.root, false, named)}${x.deps.length ? `<ol class="iss-deps">${x.deps.map(d => `<li>${row(d, true)}</li>`).join('')}</ol>` : ''}</li>`).join('')}</ol>`;
};

/* ---------- one problem ---------- */
function detail(i) {
  const [c, word] = level(i), root = rootOf(i), a = i.action, ev = i.evidence || [], [does, safe] = a ? App.does(a.id) : ['', ''];
  let act;
  if (root !== i) act = `<h3>${t('Sửa nguyên nhân trước', 'Fix the cause first')}</h3><p>${t('Mục này do một mục khác gây ra. Sửa riêng nó lúc này sẽ hỏng lại.', 'Another problem is causing this one. Fix that first, or this will come back.')}</p><button type="button" class="btn" id="iss-root" data-a="issue:${esc(root.code)}">${esc(T(root.title))}${ic('right', 18)}</button>`;
  else if (a && App.busy()) act = `<p>${t('Đang có việc khác chạy. Sửa được mục này khi việc đó xong.', 'Something else is running. You can fix this when it\'s done.')}</p><button type="button" class="btn line" id="iss-job" data-a="job-open">${t('Xem việc đang chạy', 'View progress')}</button>`;
  else if (a) act = `${does ? `<dl class="does"><dt>${t('Nút này sẽ', 'What this does')}</dt><dd>${does}</dd><dt>${t('Không động tới', 'Not touched')}</dt><dd>${safe}</dd></dl>` : ''}${App.startBtn({ id: 'fix-' + i.code, act: a.id, args: a.args, label: T(a.label), kind: i.severity === 'critical' ? 'fix' : '' })}${a.risk && a.risk !== 'low' ? `<p class="small dim">${t('Bạn sẽ được xem trước rồi mới xác nhận.', 'You\'ll see the details before anything starts.')}</p>` : ''}`;
  else {
    const g = i.guide || { text: { vi: 'Trang này chưa sửa được mục này. Mở terminal của máy chủ, chạy lệnh dưới và chọn Kiểm tra tình trạng máy.', en: 'This page cannot fix this. Open a terminal on the server, run the command below and choose Check machine health.' }, command: 'sudo izz-immich' };
    act = `<h3>${t('Cách sửa', 'How to fix it')}</h3><p>${esc(T(g.text))}</p>${g.command ? App.cmd(g.command, 'iss-copy') + `<p class="small dim">${t('Dán vào terminal của máy chủ rồi bấm Enter.', 'Paste this into a terminal on the server and press Enter.')}</p>` : ''}`;
  }
  return `<article class="iss-d"><p class="lv">${dot(c)}<em class="${c}">${word}</em></p><h2 id="iss-h" tabindex="-1">${esc(T(i.title))}</h2>${i.summary ? `<p class="dim">${esc(T(i.summary))}</p>` : ''}
${T(i.why) ? `<h3>${t('Vì sao', 'Why')}</h3><p>${esc(T(i.why))}</p>` : ''}
${ev.length ? `<h3>${t('Máy đo được', 'What the server found')}</h3><dl class="meas">${ev.map(e => `<div><dt>${esc(T(e.label))}</dt><dd>${esc(e.value ?? t('không rõ', 'unknown'))}</dd></div>`).join('')}</dl>` : ''}
<div class="iss-act">${act}</div>${S.tech && i.tech ? `<h3>${t('Dữ liệu thô', 'Raw data')}</h3><pre tabindex="0">${esc(i.tech)}</pre>` : ''}</article>`;
}
/* The problem being read: opened from the list, or the only one of the part selected in the scene. */
function current() {
  const i = S.open && App.issue(S.open); if (i) return i;
  if (S.view !== 'home' || !S.sel || S.open || App.busy()) return null;
  const l = problems().filter(x => x.part === S.sel); return l.length === 1 ? l[0] : null;
}
App.issueDetail = () => { const i = current(); return i ? detail(i) : ''; };

const flat = list => `<ol class="iss">${list.map(i => `<li>${row(i, rootOf(i) !== i)}</li>`).join('')}</ol>`;
App.panelIssues = () => {
  const d = App.issueDetail(); if (d) return d;
  const job = App.panelJob(); if (S.open === '@job' && job) return job;
  const doing = job && App.busy() ? S.job.job.action : null, all = problems().filter(i => !doing || !i.action || i.action.id !== doing); if (!all.length) return job;
  /* While a job or its result is on screen, that comes first and there is no second big button. */
  if (job) return `${job}<section class="iss-list"><h3>${t('Còn lại', 'Still to do')}</h3>${flat(all)}</section>`;
  const first = all.find(i => rootOf(i) === i) || all[0], rest = all.filter(i => i !== first);
  return hero(first) + (rest.length ? `<section class="iss-list"><h3>${t(`Sau đó, ${rest.length} việc nữa`, `Then ${rest.length} more`)}</h3>${flat(rest)}</section>` : '');
};

/* ---------- opening and closing ---------- */
let focus = null;
App.focusNext = id => { focus = id; };
App.onRender(() => { if (!focus) return; const e = document.getElementById(focus); focus = null; if (e) { e.focus({ preventScroll: true }); if (e.id.startsWith('iss-') && e.id !== 'iss-h') e.scrollIntoView({ block: 'nearest' }); } });
App.on('issue', code => {
  const was = S.open || (current() || {}).code, i = code && App.issue(code);
  S.open = i ? i.code : null;
  if (S.view === 'home') S.sel = i ? i.part : null;
  App.focusNext(i ? 'iss-h' : 'iss-' + was);
  App.render(); App.$('#page').scrollTop = 0;
});
document.addEventListener('keydown', ev => { if (ev.key === 'Escape' && !App.$('#dlg').open && (S.open || (S.view === 'home' && S.sel))) App.actions.issue(''); });
})();

/* Work: ask for the plan, confirm by risk, run, and show every step until the result was measured. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic, $ = App.$;

/* ---------- what went wrong, in words ---------- */
/* An answer from the server carries .text. Without it nobody knows whether the request arrived. */
const answered = e => !!(e && e.text) && !/^(NETWORK|OFFLINE|TIMEOUT|LOST|HELPER_TIMEOUT)$/.test(e.code || '');
const refuse = r => { const x = r && r.error ? r : r && r.plan && r.plan.error ? r.plan : null; if (x) throw Object.assign(new Error(x.error), { code: x.error, text: x.message }); return r; };
function explain(e, running) {
  if (!answered(e)) return running
    ? [t('Không rõ việc đã bắt đầu chưa', 'Not sure if this started'), t('Mất kết nối đúng lúc gửi. Đừng bấm lại ngay. Khi nối lại được, trang sẽ hiện việc đang chạy nếu có.', 'The connection dropped while sending. Don\'t press it again yet. Once you\'re reconnected, any running job will show up here.')]
    : [t('Chưa nối được tới máy chủ', 'Can\'t reach the server'), t('Chưa có gì thay đổi. Kiểm tra máy chủ đang bật và đường kết nối còn mở, rồi thử lại.', 'Nothing was changed. Make sure the server is on and you\'re connected, then try again.')];
  return [t('Chưa bắt đầu được', 'Couldn\'t start'), T(e.text) + ' ' + t('Chưa có gì thay đổi trên máy.', 'Nothing was changed on the server.')];
}
function showError(e, running) {
  const [title, text] = explain(e, running), busy = App.busy();
  P = null;
  App.dialog({ title, body: `<p>${esc(text)}</p>${S.tech && e && e.code ? `<p class="small dim">${esc(e.code)}</p>` : ''}`, actions: busy ? [{ label: t('Xem việc đang chạy', 'View progress'), a: 'job-open' }] : [] });
  if (!answered(e) && running) Promise.resolve(App.data.refresh()).catch(() => { /* the page already says that the connection is lost */ });
}

/* ---------- plan -> confirm -> run ---------- */
let P = null;                                                   // the plan on screen: {action,args,id,plan,at,sending}
App.starting = null;
async function getPlan(action, args) { const r = refuse(await App.data.plan(action, args)); return { action, args, id: r.plan_id, plan: r.plan, at: performance.now() }; }
const same = (a, b) => JSON.stringify([a.risk, a.changes, a.warnings]) === JSON.stringify([b.risk, b.changes, b.warnings]);

App.start = async (action, args = {}, btn = null) => {
  if (App.starting) return;
  if (App.busy()) return showError({ code: 'BUSY', text: { vi: 'Đang có việc khác chạy. Đợi việc đó xong rồi làm tiếp.', en: 'Another operation is running. Wait for it to finish.' } });
  App.starting = btn || action; App.render();
  try {
    P = await getPlan(action, args || {});
    if (P.plan.risk === 'low') await send('');
    else if (P.plan.risk === 'high' && S.session && S.session.pin_set === false) askNewPin();
    else confirm();
  } catch (e) { showError(e, !!(P && P.sending)); }
  App.starting = null; App.render();
};
App.on('start', (action, el) => { let a = {}; try { a = JSON.parse(el.dataset.args || '{}'); } catch { a = {}; } App.start(action, a, el.id); });
App.on('fix', code => { const i = App.issue(code); if (i && i.action) App.start(i.action.id, i.action.args, 'fix-' + code); });

function confirm(note) {
  const { plan, action } = P, high = plan.risk === 'high', [, safe] = App.does(action), ch = plan.changes || [], wa = plan.warnings || [];
  const said = wa.some(w => /không động tới|không định dạng/i.test(w.vi || ''));
  const i = App.problems().find(x => x.action && x.action.id === action && x.severity === 'critical');
  App.dialog({
    title: T(plan.title), close: false,
    body: `<div class="plan">${note ? `<p class="plan-note" role="alert">${esc(note)}</p>` : ''}${plan.minutes ? `<p class="dim">${t(`Mất khoảng ${App.num(plan.minutes)} phút.`, `Takes about ${App.num(plan.minutes)} min.`)}</p>` : ''}
${ch.length ? `<h3>${t('Máy sẽ làm', 'What will happen')}</h3><ol>${ch.map(x => `<li>${esc(T(x))}</li>`).join('')}</ol>` : ''}
${wa.length ? `<h3>${t('Cần biết', 'Good to know')}</h3><ul class="${high ? 'hot' : ''}">${wa.map(x => `<li>${esc(T(x))}</li>`).join('')}</ul>` : ''}
${safe && !said ? `<h3>${t('Không động tới', 'Not touched')}</h3><p>${safe}</p>` : ''}
${high ? `<label class="plan-read"><input type="checkbox" id="plan-read" aria-describedby="plan-err"><span>${t('Tôi đã đọc các điều trên', 'I\'ve read the points above')}</span></label>
<label class="field" for="plan-pin"><span>${t('Mã PIN 6 số', '6-digit PIN')}</span><input id="plan-pin" class="pin" type="password" inputmode="numeric" autocomplete="off" maxlength="6" aria-describedby="plan-err"></label>` : ''}
<p id="plan-err" class="plan-err" role="alert"></p></div>`,
    actions: [{ id: 'plan-go', a: 'plan-go', label: T(plan.title), kind: i ? 'fix' : '' }, { a: 'close-dialog', label: t('Để sau', 'Not now'), kind: 'line' }],
  });
}
const complain = (text, field) => { const e = $('#plan-err'); if (e) e.textContent = text; const f = field && $(field); if (f) f.focus(); };

App.on('plan-go', async () => {
  if (!P || P.sending) return;
  let pin = '';
  if (P.plan.risk === 'high') {
    if (!$('#plan-read').checked) return complain(t('Đánh dấu ô đã đọc rồi bấm lại.', 'Tick the box above first.'), '#plan-read');
    pin = $('#plan-pin').value;
    if (!/^\d{6}$/.test(pin)) return complain(t('Mã PIN gồm đúng 6 số.', 'The PIN must be 6 digits.'), '#plan-pin');
  }
  const b = $('#plan-go'), p = P; b.setAttribute('aria-busy', 'true'); complain('');
  try {
    if (performance.now() - p.at > 280e3 && !await renew(p)) return;             // plans live for 5 minutes
    await send(pin);
  } catch (e) {
    p.sending = false;
    const code = (e && e.code) || '';
    if (answered(e) && /^PLAN/.test(code)) {
      try { if (await renew(p)) await send(pin); } catch (e2) { showError(e2, p.sending); }
    } else if (answered(e) && /PIN|LOCK/.test(code)) {
      const text = T(e.text); try { await renew(p); } catch (e2) { return showError(e2, false); }   // the plan may be spent: a retry needs a new one
      const f = $('#plan-pin'); if (f) f.value = ''; complain(text, '#plan-pin');
    } else showError(e, true);
  } finally { const x = $('#plan-go'); if (x) x.removeAttribute('aria-busy'); }
});
/* A new plan is used in silence only if it says exactly what the person has read. */
async function renew(p) {
  const n = await getPlan(p.action, p.args), ok = same(n.plan, p.plan); if (P !== p) return false; P = n;
  if (!ok) confirm(t('Việc sẽ làm đã thay đổi từ lúc bạn mở. Hãy đọc lại.', 'The plan has changed since you opened this. Please read it again.'));
  return ok;
}
async function send(pin) {
  P.sending = true;
  const r = refuse(await App.data.run(P.id, pin)); P = null; App.closeDialog();
  if (S.view === 'home') { S.sel = null; S.open = '@job'; } else S.open = null;
  if (!S.job || (r && r.job_id && S.job.job.id !== r.job_id)) await Promise.resolve(App.data.refresh()).catch(() => App.toast(t('Đã bắt đầu, đang chờ tiến trình.', 'Started. Waiting for progress.')));
  App.focusNext('job-h'); App.render(); const p = $('#page'); p.scrollTop = 0; scrollTo(0, 0);
}

/* Without a PIN nothing risky can run. It is set at the terminal of the server, never here. */
function askNewPin() {
  App.dialog({ title: t('Đặt mã PIN trước', 'Set a PIN first'), close: false,
    body: `<div class="plan"><p>${t('Việc khó quay lại cần mã PIN 6 số, để người khác cầm máy của bạn không bấm nhầm. Đặt mã trên máy chủ bằng lệnh này:', 'Anything that\'s hard to undo needs a 6-digit PIN, so nobody can start it by accident from your device. Set the PIN on the server with this command:')}</p>${App.kit.cmd('sudo izz-immich web pin-reset')}</div>`,
    actions: [{ id: 'pin-check', a: 'pin-check-plan', label: t('Tôi đã đặt xong', 'Done, I\'ve set it') }, { a: 'close-dialog', label: t('Để sau', 'Not now'), kind: 'line' }] });
}
App.on('pin-check-plan', async () => { if (await App.kit.pinCheck() && P) confirm(); });
document.addEventListener('keydown', ev => { const go = { 'plan-pin': 'plan-go' }[ev.target.id]; if (ev.key === 'Enter' && go) { ev.preventDefault(); App.actions[go](); } });

/* ---------- the job on screen ---------- */
const WORD = {
  running: () => t('Đang chạy', 'Running'), succeeded: () => t('Đã xác minh', 'Done and verified'), verify_failed: () => t('Đã làm, chưa đạt khi đo lại', 'Done, but the problem is still there'),
  failed: () => t('Không xong', 'Failed'), interrupted: () => t('Bị ngắt giữa chừng', 'Interrupted'), needs_reboot: () => t('Chờ khởi động lại máy', 'Restart needed'),
};
const word = s => (Object.hasOwn(WORD, s) ? WORD[s]() : t('Không rõ kết quả', 'Result unknown'));
const live = () => (S.job && S.job.job && !(S.job.job.state !== 'running' && App.store.get('seen-job') === S.job.job.id) ? S.job : null);
/* The step to show: the running or failed one, else the first that is not done. */
const at = j => { const n = j.steps.findIndex(s => s.state === 'run' || s.state === 'fail'); return n >= 0 ? n : j.steps.findIndex(s => s.state !== 'ok'); };
const UNIT = { files: ['tệp', 'files'], photos: ['ảnh', 'photos'], assets: ['ảnh và video', 'photos and videos'], packages: ['gói', 'packages'] };
function amount(p) {
  if (!p || !Number.isFinite(+p.done)) return '';
  if (/^(b|bytes)$/i.test(p.unit)) return +p.total ? `${App.gb(p.done / 1e9)} / ${App.gb(p.total / 1e9)}` : App.gb(p.done / 1e9);
  const d = Number.isInteger(+p.total) && Number.isInteger(+p.done) ? 0 : 1, u = UNIT[p.unit] ? t(...UNIT[p.unit]) : String(p.unit || '');
  return (+p.total && u !== '%' ? `${App.num(p.done, d)} / ${App.num(p.total, d)}` : App.num(p.done, d)) + (u ? ' ' + u : '');
}
const safeUrl = u => { try { const x = new URL(u); return x.protocol === 'https:' ? x.href : null; } catch { return null; } };

const HINT = {
  'backup.mount': () => t('Kiểm tra dây và nguồn của ổ, đổi cổng USB, chờ khoảng 10 giây rồi thử lại.', 'Check the disk\'s cable and power, try another USB port, wait 10 seconds, then try again.'),
  'backup.run': () => t('Kiểm tra ổ sao lưu còn cắm và còn chỗ trống, rồi thử lại.', 'Make sure the backup disk is connected and has free space, then try again.'),
  'disk.clean': () => t('Nếu vẫn thiếu chỗ, chuyển bớt tệp không thuộc Immich sang ổ khác. Đừng xoá tệp trong thư mục của Immich.', 'If space is still low, move files that aren\'t part of Immich to another disk. Don\'t delete anything in the Immich folder.'),
  'system.update': () => t('Kiểm tra máy chủ còn mạng và còn chỗ trống rồi thử lại. Nếu vẫn hỏng, chạy sudo dpkg --configure -a trong terminal của máy chủ.', 'Make sure the server is online and has free space, then try again. If it still fails, run sudo dpkg --configure -a in a terminal on the server.'),
  'tailscale.up': () => t('Liên kết đăng nhập chỉ dùng được một lúc. Thử lại để lấy liên kết mới.', 'Sign-in links expire quickly. Try again to get a new one.'),
};
function outcome(j) {
  const st = j.job.state, r = j.result, again = (label, kind = '') => App.startBtn({ id: 'job-retry', act: j.job.action, args: j.job.args, label, kind });
  const close = (k, l) => `<button type="button" class="btn ${k}" id="job-close" data-a="job-close">${l || t('Xong', 'Done')}</button>`;
  let text = '', acts = '';
  if (st === 'succeeded') {
    const n = App.problems().find(i => i.action || i.guide);
    acts = n ? `<button type="button" class="btn" id="job-next" data-a="job-next:${esc(n.code)}">${t('Tiếp theo: ', 'Next: ')}${esc(T(n.title))}</button>${close('line')}` : close('');
  } else if (st === 'needs_reboot') {
    text = `<p>${t('Lưu mọi việc đang làm trên máy chủ rồi chạy lệnh dưới. Trang này nối lại khi máy bật xong, sau đó bấm Làm tiếp.', 'Save any open work on the server, then run the command below. This page reconnects when the server is back. Then press Continue.')}</p>${App.cmd('sudo reboot', 'job-copy')}`;
    acts = again(t('Làm tiếp', 'Continue')) + close('line', t('Đóng', 'Close'));
  } else if (j.noReturn && j.job.action === 'immich.update') {
    text = `<p>${t('Database có thể đã chuyển sang bản mới. <b>Đừng đổi về bản cũ.</b> Hãy sửa trên bản mới, hoặc chạy lệnh dưới và chọn Sửa lỗi.', 'The database may already have been converted. <b>Don\'t go back to the old version.</b> Repair the new one, or run the command below and choose Repair.')}</p>${App.cmd('sudo izz-immich', 'job-copy')}`;
    const n = App.problems()[0];
    acts = (n ? `<button type="button" class="btn fix" id="job-next" data-a="job-next:${esc(n.code)}">${t('Xem cách sửa', 'See the fix')}</button>` : `<button type="button" class="btn" data-a="refresh" id="job-again">${t('Đo lại', 'Check again')}</button>`) + close('line', t('Đóng', 'Close'));
  } else {
    if (st === 'interrupted') text = `<p>${t('Máy chủ hoặc trang điều khiển đã khởi động lại giữa chừng. Việc này không tự chạy lại.', 'The server or this control panel restarted partway through. The job won\'t resume on its own.')}</p>`;
    else if (!r) text = `<p>${t('Không có kết quả đo lại, nên không coi là đã xong.', 'The result couldn\'t be checked, so this doesn\'t count as done.')}</p>`;
    const h = Object.hasOwn(HINT, j.job.action) && !(r && T(r.detail)) ? HINT[j.job.action]() : ''; if (h) text += `<p>${h}</p>`;
    acts = again(t('Thử lại', 'Try again')) + close('line', t('Đóng', 'Close'));
  }
  return `${r && T(r.detail) ? `<p>${esc(T(r.detail))}</p>` : ''}${text}${j.measures.length ? `<table class="ba"><thead><tr><td></td><th scope="col">${t('Trước', 'Before')}</th><th scope="col">${t('Sau', 'After')}</th></tr></thead><tbody>${j.measures.map(m => `<tr><th scope="row">${esc(T(m.label))}</th><td>${esc(m.before)}</td><td><b>${esc(m.after)}</b></td></tr>`).join('')}</tbody></table>` : ''}<div class="acts">${acts}</div>`;
}

App.panelJob = () => {
  const j = live(); if (!j) return '';
  const st = j.job.state, run = st === 'running', n = j.steps.length, k = at(j), cur = j.steps[k], good = st === 'succeeded', link = run && j.links[j.links.length - 1], href = link && safeUrl(link.url);
  const steps = j.steps.map((s, i) => {
    const state = s.state === 'run' && !run ? 'cut' : s.state;              // a job that ended has no running step
    const w = { ok: t('đã đạt', 'done'), run: t('đang chạy', 'running'), fail: t('không đạt', 'failed'), cut: t('dừng ở đây', 'stopped here') }[state] || t('chưa tới', 'not started');
    const nr = j.noReturn === s.id ? `<li class="nr">${run ? t('Từ đây không dừng được. Đừng tắt máy, đừng rút điện.', 'This can\'t be stopped from here on. Don\'t turn off or unplug the server.') : t('Từ bước này không quay lại được, chỉ có thể sửa tiếp.', 'There\'s no going back from this step.')}</li>` : '';
    return `${nr}<li class="is-${state}" ${state === 'run' ? 'aria-current="step"' : ''}>${ic({ ok: 'check', run: 'spin', fail: 'close', cut: 'close' }[state] || 'wait', 20, state === 'run' ? 'turn' : '')}<div><b>${esc(T(s.title))}</b><span class="sr">, ${w}</span>${T(s.check) ? `<span>${{ ok: t('Đạt: ', 'Checked: '), fail: t('Không đạt: ', 'Failed: '), cut: t('Chưa kiểm: ', 'Not checked: ') }[state] || t('Sẽ kiểm: ', 'To check: ')}${esc(T(s.check))}</span>` : ''}</div>${state === 'run' ? '<span class="amt" data-amt></span>' : ''}</li>`;
  }).join('');
  return `<section class="job" id="job" data-state="${esc(st)}" aria-labelledby="job-h"><div class="job-now"><p class="job-w">${run ? '' : ic(good ? 'check' : 'alert', 20)}<span>${word(st)}</span>${run ? '<span class="el" data-el></span>' : ''}</p>
<h2 id="job-h" tabindex="-1">${esc(T(!run && j.result && T(j.result.title) ? j.result.title : j.job.title))}</h2>
${n ? `<div class="segs" aria-hidden="true">${j.steps.map(s => `<i class="is-${s.state}${j.noReturn === s.id ? ' cutline' : ''}"><u ${s.state === 'run' ? 'data-fill' : ''}></u></i>`).join('')}</div>` : ''}
${run ? `<p class="job-at">${cur ? `${t(`Bước ${k + 1} trên ${n}: `, `Step ${k + 1} of ${n}: `)}${esc(T(cur.title))}` : t('Đang bắt đầu', 'Starting')}</p>` : ''}</div>
${run && S.offline ? `<p class="job-off" role="alert">${t('Mất kết nối. Việc này chạy trên máy chủ, không phụ thuộc trang này. Trang đang nối lại.', 'Connection lost. The job is still running on the server. Reconnecting.')}</p>` : ''}
${link ? `<div class="job-link"><p>${t('Mở liên kết, đăng nhập, rồi quay lại đây. Trang tự biết khi xong.', 'Open the link, sign in, then come back here. This page updates by itself.')}</p>${href ? `<a class="btn" id="job-url" href="${esc(href)}" target="_blank" rel="noopener noreferrer">${esc(T(link.title))}${ic('open', 18)}</a><p class="small dim">${esc(new URL(href).host)}</p>` : `<p class="small dim">${esc(link.url)}</p>`}</div>` : ''}
${run ? '' : `<div class="job-out">${outcome(j)}</div>`}
<ol class="steps">${steps}</ol>${run ? `<p class="small dim">${t('Có thể đóng trang này. Việc vẫn chạy trên máy chủ, mở lại sẽ thấy tiếp.', 'You can close this page. The job keeps running on the server.')}</p>` : ''}
${S.tech ? `<h3>${t('Nhật ký', 'Log')}</h3><pre id="job-log" tabindex="0"></pre>` : ''}</section>`;
};

/* ---------- a bar that keeps the running step in view wherever the panel is not ---------- */
document.body.insertAdjacentHTML('beforeend', '<div id="jobdock"></div>');
const SHOWS = ['home', 'backup', 'update'];
App.region('jobdock', () => {
  const j = live(), guest = document.documentElement.dataset.guest;
  if (!j || S.view === 'setup' || S.view === 'pair' || (S.view === 'home' && guest) || (S.session && S.session.paired === false)) return '';
  const inPage = SHOWS.includes(S.view) && !(S.open && S.open !== '@job') && !(S.view === 'home' && S.sel), st = j.job.state, k = at(j), cur = j.steps[k];
  if (inPage) return '';
  return `<button type="button" id="dock-b" data-a="job-open" data-state="${esc(st)}">${ic(st === 'running' ? 'spin' : st === 'succeeded' ? 'check' : 'alert', 22, st === 'running' ? 'turn' : '')}<span><b>${esc(T(st === 'running' && cur ? cur.title : j.job.title))}</b><span>${st === 'running' ? (cur ? t(`Bước ${k + 1} trên ${j.steps.length}`, `Step ${k + 1} of ${j.steps.length}`) : t('Đang bắt đầu', 'Starting')) + ' <span data-amt></span>' : word(st)}</span></span>${ic('right', 18)}</button>`;
});

App.on('job-open', () => {
  App.closeDialog();
  const show = () => { if (S.view === 'home') { S.sel = null; S.open = '@job'; } else { S.open = null; scrollTo(0, 0); } App.focusNext('job-h'); App.render(); $('#page').scrollTop = 0; };
  if (SHOWS.includes(S.view)) return show();
  addEventListener('hashchange', () => setTimeout(show), { once: true }); App.go('home');
});
const dismiss = () => { if (S.job && !App.busy()) { App.store.set('seen-job', S.job.job.id); S.job = null; } if (S.open === '@job') S.open = null; };
App.on('job-close', () => { dismiss(); App.render(); $('#page').focus({ preventScroll: true }); });
App.on('job-next', code => { dismiss(); App.actions.issue(code); });

/* Numbers that change every second are written straight into the page, so nothing is redrawn and focus stays. */
let said = '';
App.onRender(() => {
  const j = S.job; if (!j || !j.job) return;
  if (!live()) { S.job = null; if (S.open === '@job') S.open = null; App.render(); return; }
  const cur = j.steps.find(s => s.state === 'run'), p = cur && j.progress[cur.id], put = (e, v) => { if (e.textContent !== v) e.textContent = v; };
  document.querySelectorAll('[data-amt]').forEach(e => put(e, amount(p)));
  const f = $('#job [data-fill]'); if (f) { const know = p && +p.total > 0; f.classList.toggle('free', !know); f.style.width = know ? Math.min(100, p.done / p.total * 100) + '%' : ''; }
  const e = $('#job [data-el]'); if (e) {
    const now = S.status && S.status.measured_at && S.age != null ? S.status.measured_at + S.age : Date.now() / 1000, s = Math.max(0, Math.floor(now - j.job.started_at));      // the clock of the server, not of this device
    put(e, j.job.started_at ? (s >= 3600 ? Math.floor(s / 3600) + ':' : '') + String(Math.floor(s / 60) % 60).padStart(s >= 3600 ? 2 : 1, '0') + ':' + String(s % 60).padStart(2, '0') : '');
  }
  const l = $('#job-log'); if (l) { const v = j.log.slice(-80).join('\n') || t('Chưa có dòng nào.', 'Nothing yet.'); if (l.textContent !== v) { const end = l.scrollHeight - l.scrollTop - l.clientHeight < 30; l.textContent = v; if (end) l.scrollTop = l.scrollHeight; } }
  const key = j.job.id + j.job.state + (cur ? cur.id : '');
  if (key !== said) { said = key; App.say(j.job.state === 'running' ? (cur ? T(cur.title) : '') : word(j.job.state) + '. ' + T((j.result && j.result.title) || j.job.title)); }
});
})();

/* Backup page. Restoring is never started here: the page only hands over the commands. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc;
const B = { pick: null, change: false, how: false, all: false };
const FS = ['ext4', 'xfs', 'btrfs'];                           // what the backup script can use
const num = x => x != null && Number.isFinite(+x);
const when = e => { const d = new Date(e * 1000), n = new Date(); n.setDate(n.getDate() + 1); return `${App.clock(e)} ${d.toDateString() === n.toDateString() ? t('ngày mai', 'tomorrow') : App.date(e)}`; };
const facts = rows => `<dl class="meas">${rows.filter(Boolean).map(([k, v]) => `<div><dt>${k}</dt><dd>${v == null || v === '' ? t('không rõ', 'unknown') : esc(v)}</dd></div>`).join('')}</dl>`;

/* ---------- choosing a disk ---------- */
const reason = d => d.use === 'system' ? t('Đang chứa hệ điều hành. Bản sao phải nằm trên ổ khác.', 'This disk runs the operating system. Backups need a different disk.')
  : d.use === 'data' ? t('Đang chứa ảnh gốc. Bản sao phải nằm trên ổ khác.', 'This disk holds your original photos. Backups need a different disk.')
  : !d.fstype ? t('Ổ chưa có định dạng.', 'This disk isn\'t formatted.')
  : !FS.includes(d.fstype) ? t(`Định dạng ${d.fstype} chưa dùng được. Cần ext4, xfs hoặc btrfs.`, `This disk uses ${d.fstype}. It needs to be ext4, xfs or btrfs.`)
  : t('Công cụ không cho dùng ổ này. Có thể nó nằm chung ổ vật lý với hệ thống hoặc ảnh.', 'This disk can\'t be used. It may be part of the same physical disk as the system or your photos.');
function picker() {
  const all = S.status.disks;
  const scan = `<button type="button" class="btn line" id="bk-scan" data-a="bk-scan">${t('Tìm lại ổ', 'Scan for disks')}</button>`;
  if (!Array.isArray(all)) return `<h3>${t('Chưa đọc được danh sách ổ', 'Couldn\'t read the list of disks')}</h3><p class="dim">${t('Máy tự đo lại mỗi 30 giây. Nếu vẫn vậy, chạy lệnh dưới trong terminal và chọn Sao lưu ngay.', 'The server checks every 30 seconds. If this doesn\'t go away, run the command below in a terminal and choose Back up now.')}</p>${App.cmd('sudo izz-immich', 'bk-c0')}<div class="acts">${scan}</div>`;
  const good = d => (d.ok_for || []).includes('backup') && d.uuid && !['system', 'data'].includes(d.use), ok = all.filter(good), no = all.filter(d => !good(d)), m = S.status.metrics || {}, used = num(m.disk_total_gb) && num(m.disk_free_gb) ? m.disk_total_gb - m.disk_free_gb : null;
  if (B.pick && !ok.some(d => d.uuid === B.pick)) B.pick = null;
  const name = d => esc(d.label || d.uuid), size = d => `${App.gb(d.size_gb)}, ${t('trống', 'free')} ${App.gb(d.free_gb)}`;
  const chosen = ok.find(d => d.uuid === B.pick) || (ok.length === 1 ? ok[0] : null);
  return `${ok.length ? `<fieldset class="disks"><legend>${t('Chọn ổ giữ bản sao', 'Choose a backup disk')}</legend>${ok.map((d, i) => `<label for="bk-d-${i}"><input type="radio" name="bk-disk" id="bk-d-${i}" value="${esc(d.uuid)}" ${chosen === d ? 'checked' : ''}><span><b>${name(d)}</b><span>${size(d)}${d.use === 'backup' ? t(', đang dùng để sao lưu', ', current backup disk') : ''}</span>${num(used) && num(d.free_gb) && d.free_gb < used && d.use !== 'backup' ? `<span class="amber">${t(`Có thể không đủ chỗ: ổ chính đang dùng ${App.gb(used)}.`, `May be too small: ${App.gb(used)} is used on the main disk.`)}</span>` : ''}</span></label>`).join('')}</fieldset>
<p class="small dim">${t('Không định dạng ổ. Tệp đang có trên ổ được giữ nguyên.', 'The disk won\'t be formatted. Files already on it are kept.')}</p><p id="bk-err" class="plan-err" role="alert"></p><div class="acts"><button type="button" class="btn" id="bk-setup" data-a="bk-setup" ${App.starting === 'bk-setup' ? 'aria-busy="true"' : ''}>${chosen ? t('Sao lưu mỗi đêm vào ', 'Back up every night to ') + name(chosen) : t('Bật sao lưu mỗi đêm', 'Turn on nightly backup')}</button>${scan}</div>`
  : `<h3>${t('Chưa có ổ nào dùng được', 'No suitable disk yet')}</h3><ol class="todo"><li><b>${t('Cắm một ổ rời vào máy chủ', 'Plug an external disk into the server')}</b><span>${num(used) ? t(`Chọn ổ còn trống hơn ${App.gb(used)}, bằng phần đang dùng trên ổ chính.`, `It needs more than ${App.gb(used)} of free space, as much as the main disk uses now.`) : t('Chọn ổ lớn hơn phần ảnh đang có.', 'It should be big enough for all your photos.')}</span></li>
<li><b>${t('Ổ cần định dạng ext4, xfs hoặc btrfs', 'The disk must be formatted as ext4, xfs or btrfs')}</b><span>${t('Trang này không định dạng ổ, vì việc đó xoá sạch mọi tệp trên ổ. Dùng ứng dụng Disks của Ubuntu. Máy chủ không có màn hình thì định dạng trên một máy Ubuntu khác rồi mang về.', 'This page never formats disks, because that erases everything on them. Use the Disks app in Ubuntu. If the server has no screen, format the disk on another Ubuntu computer.')}</span></li>
<li><b>${t('Bấm Tìm lại ổ', 'Press Scan for disks')}</b><span>${t(`Máy quét ổ mỗi 30 giây, lần cuối lúc ${App.clock(S.status.measured_at)}.`, `The server scans every 30 seconds, last at ${App.clock(S.status.measured_at)}.`)}</span></li></ol><div class="acts">${scan}</div>`}
${no.length ? `<h3>${t('Ổ không dùng để sao lưu được', 'Disks that can\'t be used')}</h3><ul class="plain">${no.map(d => `<li><b>${name(d)}</b><span>${reason(d)}</span></li>`).join('')}</ul>` : ''}`;
}
document.addEventListener('change', e => { if (e.target.name === 'bk-disk') { B.pick = e.target.value; App.render(); } });
App.on('bk-setup', () => {
  const c = document.querySelector('input[name=bk-disk]:checked');
  if (!c) { App.$('#bk-err').textContent = t('Chọn một ổ ở trên trước.', 'Choose a disk first.'); return; }
  B.pick = c.value; App.start('backup.setup', { disk: c.value }, 'bk-setup');
});
App.on('bk-scan', async () => {
  try { await App.data.refresh(); } catch { App.toast(t('Chưa nối được tới máy chủ.', 'Can\'t reach the server.')); return; }
  App.toast(t(`Danh sách ổ đo lúc ${App.clock(S.status && S.status.measured_at)}. Vừa cắm ổ thì chờ 30 giây.`, `Disks as of ${App.clock(S.status && S.status.measured_at)}. If you just plugged one in, wait 30 seconds.`));
});
App.on('bk-change', () => { B.change = !B.change; App.render(); });
App.on('bk-how', () => { B.how = !B.how; App.render(); });
App.on('bk-all', () => { B.all = !B.all; App.render(); });

/* ---------- parts of the page ---------- */
const STATE = { ok: () => t('Đủ', 'Complete'), partial: () => t('Thiếu', 'Incomplete'), failed: () => t('Hỏng', 'Failed') };
function sets(b) {
  const l = [...(b.sets || [])].sort((x, y) => y.at - x.at), show = B.all ? l : l.slice(0, 5);
  if (!l.length) return `<section><h3>${t('Các bộ sao lưu', 'Backups')}</h3><p class="dim">${b.sets ? t('Chưa có bộ nào.', 'None yet.') : t('Chưa đọc được danh sách.', 'Couldn\'t read the list.')}</p></section>`;
  return `<section><h3>${t('Các bộ sao lưu', 'Backups')}</h3><table class="sets"><thead class="sr"><tr><th>${t('Lúc', 'Time')}</th><th>${t('Ảnh', 'Photos')}</th><th>${t('Tình trạng', 'State')}</th></tr></thead><tbody>${show.map(x => `<tr><th scope="row"><b>${esc(when(x.at))}</b><span>Immich ${esc(x.version || t('không rõ bản', 'unknown version'))}</span></th><td>${num(x.assets) ? App.num(x.assets) + t(' ảnh', ' photos') : t('không rõ số ảnh', 'photo count unknown')}</td><td class="s-${esc(x.state)}">${STATE[x.state] ? STATE[x.state]() : t('Không rõ', 'Unknown')}</td></tr>`).join('')}</tbody></table>${l.length > 5 ? `<button type="button" class="btn line" id="bk-all" data-a="bk-all">${B.all ? t('Thu gọn', 'Show fewer') : t(`Xem cả ${l.length} bộ`, `Show all ${l.length}`)}</button>` : ''}</section>`;
}
const tests = () => `<section><h3>${t('Thử xem bản sao có dùng được không', 'Make sure your backup works')}</h3><ul class="tests">
<li><div><b>${t('Khôi phục thử', 'Test restore')}</b><span>${App.does('backup.restoretest')[0]}</span></div>${App.startBtn({ id: 'bk-test', act: 'backup.restoretest', label: t('Khôi phục thử', 'Test restore'), kind: 'line' })}</li>
<li><div><b>${t('Kiểm tra bộ sao lưu', 'Verify the backup')}</b><span>${App.does('backup.verify')[0]} ${t('Nhiều ảnh thì có thể mất vài giờ.', 'This can take hours if you have a lot of photos.')}</span></div>${App.startBtn({ id: 'bk-verify', act: 'backup.verify', label: t('Kiểm tra', 'Verify'), kind: 'line' })}</li></ul></section>`;
function restore(b) {
  const l = (b.sets || []).filter(x => x.state === 'ok').sort((x, y) => y.at - x.at)[0];
  return `<section><h3>${t('Khi cần lấy lại ảnh', 'Getting your photos back')}</h3><p class="dim">${t('Khôi phục thay cả database đang dùng, nên chỉ làm trong terminal, nơi công cụ hỏi lại từng bước.', 'Restoring replaces the live database, so it\'s only done in a terminal, where the tool confirms every step.')}</p>
<button type="button" class="btn line" id="bk-how" data-a="bk-how" aria-expanded="${B.how}">${B.how ? t('Ẩn cách khôi phục', 'Hide steps') : t('Xem cách khôi phục', 'See how to restore')}</button>${B.how ? `<ol class="todo">
<li><b>${t('Mở terminal của máy chủ, giữ cho việc sống khi rớt mạng', 'Start a session that survives a dropped connection')}</b>${App.cmd('tmux new -s izz', 'bk-c1')}<span>${t('Chưa có tmux thì cài trước:', 'If tmux isn\'t installed, install it first:')}</span>${App.cmd('sudo apt install tmux', 'bk-c2')}</li>
<li><b>${t('Mở công cụ', 'Open the tool')}</b>${App.cmd('sudo izz-immich', 'bk-c3')}</li>
<li><b>${t('Chọn lần lượt', 'Choose these menu items in order')}</b><span>${t('Chuyển sang chế độ nâng cao, Sao lưu & khôi phục, Khôi phục từ một bộ sao lưu.', 'Switch to advanced mode, Backup & restore, Restore from a backup set.')}</span></li>
<li><b>${t('Chọn bộ theo ngày giờ', 'Pick a backup by date and time')}</b><span>${l ? t(`Bộ đủ gần nhất: ${when(l.at)}.`, `Latest complete backup: ${when(l.at)}.`) : t('Chưa thấy bộ nào đủ.', 'No complete backup was found.')} ${t('Ảnh thêm sau lúc đó có thể không hiện trong Immich.', 'Photos added after that may not show up in Immich.')}</span></li></ol>` : ''}</section>`;
}

App.view('backup', {
  title: () => t('Sao lưu', 'Backup'), part: 'backup',
  render() {
    const d = App.issueDetail(); if (d) return d;
    const job = App.panelJob(), head = (h, p, body = '') => `<div class="pg">${job}<section><h2 class="pg-h">${h}</h2>${p ? `<p class="dim">${p}</p>` : ''}${body}</section>`;
    const s = S.status, b = s && s.backup;
    if (!s || S.offline || S.stale || !b || b.enabled == null) return head(t('Không rõ tình trạng sao lưu', 'Backup status unknown'), b && b.last_ok_at ? t(`Theo số đo lúc ${App.clock(s.measured_at)}, bản tốt gần nhất là ${esc(when(b.last_ok_at))}.`, `As of ${App.clock(s.measured_at)}, the last good backup was made at ${esc(when(b.last_ok_at))}.`) : t('Máy chưa đo được phần này.', 'The server couldn\'t check this.'), `<div class="acts"><button type="button" class="btn line" id="bk-again" data-a="refresh">${t('Kiểm tra lại', 'Check again')}</button></div>`) + (s && b && b.enabled ? restore(b) : '') + '</div>';
    if (s.installed === false) return head(t('Chưa cài Immich', 'Immich isn\'t installed'), t('Cài xong mới có ảnh để sao lưu.', 'There is nothing to back up yet.'), `<div class="acts"><button type="button" class="btn" id="bk-in" data-a="go:setup">${t('Cài Immich', 'Install Immich')}</button></div>`) + '</div>';
    if (!b.enabled) return head(t('Ảnh chưa có bản sao lưu', 'Your photos aren\'t backed up'), t('Nếu ổ chính hỏng, ảnh sẽ mất. Cần một ổ thứ hai để giữ bản sao mỗi đêm.', 'If the main disk fails, you lose your photos. A second disk can keep a copy, updated every night.'), picker()) + '</div>';
    const iss = App.problems().filter(i => i.part === 'backup'), last = (b.sets || []).filter(x => x.state === 'ok').sort((x, y) => y.at - x.at)[0], im = s.immich || {}, m = s.metrics || {};
    const old = b.last_ok_at && s.measured_at - b.last_ok_at > 48 * 3600, more = last && num(last.assets) && num(im.assets) ? im.assets - last.assets : null;
    const title = iss.length ? esc(T(iss[0].title)) : !b.last_ok_at ? t('Chưa có bản sao lưu nào xong', 'No backup completed yet') : old ? t('Bản sao lưu đã cũ', 'Your backup is out of date') : t(`Đã sao lưu lúc ${esc(when(b.last_ok_at))}`, `Backed up at ${esc(when(b.last_ok_at))}`);
    const run = App.busy() ? '' : App.startBtn({ id: 'bk-run', act: 'backup.run', label: t('Sao lưu ngay', 'Back up now'), kind: iss.length ? 'line' : '' });
    return head(title, iss.length ? '' : more > 0 ? t(`Có ${App.num(more)} ảnh và video mới chưa sao lưu.`, `${more === 1 ? '1 new photo or video isn’t' : App.num(more) + ' new photos and videos aren’t'} backed up yet.`) : last && num(last.assets) ? t(`Bộ gần nhất có ${App.num(last.assets)} ảnh và video.`, `The latest backup has ${App.num(last.assets)} photos and videos.`) : '',
      `${iss.length ? App.issueRows(iss, iss.length > 1) : ''}${facts([[t('Bản tốt gần nhất', 'Last good backup'), b.last_ok_at ? when(b.last_ok_at) : t('chưa có', 'none yet')], [t('Lần tới', 'Next backup'), b.next_at && when(b.next_at)], [t('Ổ sao lưu', 'Backup disk'), b.disk_label], [t('Ổ còn trống', 'Free space'), num(m.backup_free_gb) ? App.gb(m.backup_free_gb) : '']])}<div class="acts">${run}</div>`)
      + (App.nightsHTML ? App.nightsHTML() : '') + tests() + sets(b) + restore(b) + `<section><h3>${t('Dùng ổ khác để sao lưu', 'Use a different backup disk')}</h3><button type="button" class="btn line" id="bk-change" data-a="bk-change" aria-expanded="${B.change}">${B.change ? t('Giữ ổ hiện tại', 'Keep this disk') : t('Chọn ổ khác', 'Choose a different disk')}</button>${B.change ? picker() : ''}</section></div>`;
  },
});
})();

/* Update page: security fixes first and apart, then each component. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic;
const COMP = {
  immich: () => ['Immich', t('Phần mềm xem và lưu ảnh', 'Your photo library')], ubuntu: () => ['Ubuntu', t('Hệ điều hành của máy chủ', 'The server\'s operating system')],
  docker: () => ['Docker', t('Phần mềm nền để chạy Immich', 'Runs Immich in the background')], tailscale: () => ['Tailscale', t('Đường vào máy từ xa', 'Remote access')], tool: () => ['izz-immich', t('Công cụ và trang này', 'This control panel')],
};
/* The same update by hand: the only way without an action, folded away when there is a button. One command per line, never chained. */
const HOW = {
  ubuntu: () => [['sudo apt update', 'sudo apt upgrade'], t('Nếu máy hỏi, đọc rồi gõ Y. Có thể cần khởi động lại sau đó.', 'If asked, read the question and type Y. You may need to restart afterwards.')],
  docker: () => [['sudo apt update', 'sudo apt install --only-upgrade docker-ce docker-ce-cli containerd.io'], t('Immich có thể ngừng khoảng một phút khi Docker khởi động lại.', 'Immich may be offline for about a minute while Docker restarts.')],
  tailscale: () => [['sudo tailscale update'], t('Nếu đang vào máy qua Tailscale, kết nối có thể rớt vài giây.', 'If you\'re connected through Tailscale, the connection may drop for a few seconds.')],
  tool: () => [['sudo izz-immich'], t('Mở công cụ trong terminal để cập nhật.', 'Open the tool in a terminal to update it.')],
  immich: () => [['sudo izz-immich'], t('Chọn Cập nhật Immich.', 'Choose Update Immich.')],
};
const major = v => { const m = /^v?(\d+)\./.exec(v || ''); return m ? +m[1] : null; };
const newMajor = u => u.id === 'immich' && major(u.current) != null && major(u.available) > major(u.current);
/* A major version this tool cannot install yet: explained, never offered. */
const jump = u => newMajor(u) && !u.action;
/* What stands in the way. Updating Immich needs a fresh backup and a healthy server. A system update or a new tool only waits for
   unfinished work: it is often how a sick server gets better, so a missing backup must not lock it. */
const NEED = /^(BACKUP_(OFF|DISK_OFFLINE|DISK_LOW|SUSPECT|CORRUPT|FAILED)|DISK_LOW)$/;
const SYSTEM = ['ubuntu', 'docker', 'tailscale'];
const blocker = id => id === 'immich' ? App.problems().find(i => !i.security && (i.severity === 'critical' || NEED.test(i.code))) : ['RESTORE_INTERRUPTED', 'UPDATE_UNVERIFIED'].map(App.issue).find(Boolean);

function terminal(u) {
  const g = u.id === 'ubuntu' && !u.action && (App.issue('PATCHES_PENDING') || {}).guide, [cmds, note] = HOW[u.id]();
  return g && g.command ? `<p>${esc(T(g.text))}</p>${App.cmd(g.command, 'up-c-' + u.id)}` : `<p class="dim">${t('Dán từng dòng vào terminal của máy chủ.', 'Paste each line into a terminal on the server.')}</p>${cmds.map((c, i) => App.cmd(c, `up-c-${u.id}-${i}`)).join('')}<p class="small dim">${note}</p>`;
}
/* The page is drawn again with every new measurement, so which commands are unfolded is remembered here. */
const unfolded = new Set();
document.addEventListener('toggle', ev => { const d = ev.target, id = d.dataset && d.dataset.up; if (id) { if (d.open) unfolded.add(id); else unfolded.delete(id); } }, true);
const fold = u => `<details class="su-more up-run" data-up="${u.id}" ${unfolded.has(u.id) ? 'open' : ''}><summary id="up-run-${u.id}">${t('Tự chạy trong terminal', 'Run it yourself in a terminal')}</summary>${terminal(u)}</details>`;
function button(u) {
  const [name] = COMP[u.id](), v = u.available, kind = u.security ? '' : 'line', start = (args, label) => App.startBtn({ id: 'up-' + u.id, act: u.action, args, label, kind });
  if (u.id === 'ubuntu') { const n = +(/\d+/.exec(v) || [0])[0]; return start({ what: u.id }, n ? t(`Cài ${n} bản vá`, `Install ${n} update${n > 1 ? 's' : ''}`) : t('Cài bản vá', 'Install updates')); }   // `available` is a phrase in the language of the server
  if (SYSTEM.includes(u.id)) return start({ what: u.id }, t(`Cập nhật ${name} lên ${v}`, `Update ${name} to ${v}`));
  if (newMajor(u)) return `<p>${t(`Immich v${major(v)} chuyển đổi database một chiều, không quay về bản cũ được. Máy sao lưu và khôi phục thử trước rồi mới nâng. Mọi điện thoại cần app Immich từ v3 trở lên.`, `Immich v${major(v)} converts the database, and that only goes one way. A backup and a test restore come first. Every phone needs Immich app v3 or later.`)}</p>` + start({ version: v }, t(`Nâng Immich lên ${v}`, `Upgrade Immich to ${v}`));
  return start({ version: u.id === 'tool' ? String(v).replace(/^v/, '') : v }, t(`Cập nhật ${name} lên ${v}`, `Update ${name} to ${v}`));
}
function offer(u) {
  if (jump(u)) return `<p>${t(`Immich v${major(u.available)} đổi cách lưu database, và chuyển đổi chỉ đi một chiều. izz-immich bản này chưa hỗ trợ lên v${major(u.available)}. Đừng tự sửa số phiên bản trong tệp cấu hình. Khi công cụ hỗ trợ, nút cập nhật sẽ hiện ở đây.`, `Immich v${major(u.available)} converts the database, and that can't be undone. This version of izz-immich doesn't support v${major(u.available)} yet. Don't change the version number by hand. An update button will appear here once it's supported.`)}</p>`;
  const b = SYSTEM.includes(u.id) && !u.action ? null : blocker(u.id);
  if (b) return `<p>${u.id !== 'immich' ? t('Chưa cập nhật được. Phải xử lý xong việc đang dở trước:', 'Can\'t update yet. Finish this first:') : t('Chưa cập nhật được. Cập nhật cần một máy khoẻ và một bản sao lưu mới, nên sửa mục này trước:', 'Can\'t update yet. Updating needs a healthy server and a recent backup, so fix this first:')}</p><button type="button" class="btn line" id="up-why-${esc(u.id)}" data-a="issue:${esc(b.code)}">${esc(T(b.title))}${ic('right', 18)}</button>`;
  if (u.action && App.busy()) return `<p class="dim">${t('Cập nhật được khi việc đang chạy xong.', 'You can update when the current job is done.')}</p>`;
  return u.action ? button(u) + fold(u) : terminal(u);
}
const row = u => {
  const [name, what] = COMP[u.id]();
  const state = u.available ? (u.security && !jump(u) ? `<em class="warn">${t('Vá bảo mật', 'Security update')}</em>` : jump(u) ? t('Thế hệ mới', 'Major version') : t('Có bản mới', 'New version')) : u.known ? t('Không có bản mới', 'Up to date') : t('Không rõ', 'Unknown');
  return `<li class="up ${u.available ? 'on' : ''}" id="up-row-${u.id}"><div class="up-top"><div><b>${name}</b><span>${what}</span></div><p>${state}</p></div>${u.available ? `<dl class="up-v"><div><dt>${t('Đang dùng', 'Installed')}</dt><dd>${esc(u.current || t('không rõ', 'unknown'))}</dd></div><div><dt>${t('Bản mới', 'New')}</dt><dd>${esc(u.available)}</dd></div></dl>${offer(u)}` : `<p class="small dim">${u.current ? esc(u.current) : t('Không rõ đang dùng bản nào', 'Installed version unknown')}</p>`}</li>`;
};

App.view('update', {
  title: () => t('Cập nhật', 'Updates'), part: 'immich',
  render() {
    const d = App.issueDetail(); if (d) return d;
    const s = S.status, job = App.panelJob(), page = (h, p, body) => `<div class="pg">${job}<section><h2 class="pg-h">${h}</h2>${p ? `<p class="dim">${p}</p>` : ''}</section>${body || ''}<div class="acts"><button type="button" class="btn line" id="up-again" data-a="refresh">${t('Kiểm tra lại', 'Check again')}</button></div></div>`;
    if (!s || S.offline || S.stale || !Array.isArray(s.updates)) return page(t('Không rõ có bản mới hay không', 'Couldn\'t check for updates'), s ? t(`Số đo cuối lúc ${App.clock(s.measured_at)}. Trang này không kết luận khi chưa đo được.`, `Last checked at ${App.clock(s.measured_at)}.`) : '');
    const own = { immich: (s.immich || {}).version, tool: s.tool_version };
    const all = Object.keys(COMP).filter(id => id !== 'immich' || s.installed !== false).map(id => { const u = s.updates.find(x => x.id === id); return u ? { ...u, known: true, available: u.available && u.available !== u.current ? u.available : null } : { id, current: own[id] || null, available: null, known: false }; });
    const sec = all.filter(u => u.available && u.security && !jump(u)), rest = all.filter(u => u.available && !sec.includes(u)), none = all.filter(u => !u.available), names = l => l.map(u => COMP[u.id]()[0]).join(', ').replace(/, ([^,]*)$/, t(' và ', ' and ') + '$1');
    const bits = [[sec, t('Bản vá bảo mật, nên cài hôm nay', 'Security updates, install today')], [rest, t('Bản mới khác, không gấp', 'Other updates, no rush')], [none, sec.length || rest.length ? t('Còn lại', 'Everything else') : '']];
    return page(sec.length ? t(`Có bản vá bảo mật cho ${names(sec)}`, `Security update for ${names(sec)}`) : rest.length ? t(`Có bản mới cho ${names(rest)}`, `New version of ${names(rest)}`) : all.every(u => u.known) ? t('Không có bản mới nào đang chờ', 'Everything is up to date') : t('Chưa thấy bản mới, nhưng có phần không rõ', 'No updates found, but some checks failed'),
      t(`Theo số đo lúc ${App.clock(s.measured_at)}.`, `Checked at ${App.clock(s.measured_at)}.`), bits.filter(b => b[0].length).map(([l, h]) => `<section>${h ? `<h3>${h}</h3>` : ''}<ul class="ups">${l.map(row).join('')}</ul></section>`).join(''));
  },
});
})();

/* Shared pieces of the setup, pairing, settings and log pages, then the first installation. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, esc = App.esc;

/* ---------- shared pieces (App.kit) ---------- */
const keep = {};                                                 // typed text by input id; html never contains it, so a redraw cannot disturb typing
const LOOP = /^(localhost|127\.|\[?::1\]?$)/;
const K = App.kit = {
  keep,
  err: e => App.T(e && (e.text || e.message)) || t('Không rõ lỗi gì. Thử lại sau ít phút.', 'Something went wrong. Try again in a few minutes.'),
  // Addresses come from the server: only http(s) may become a link, never javascript: or data:
  url: u => { try { const x = new URL(u); return /^https?:$/.test(x.protocol) ? x.href : ''; } catch { return ''; } },
  loop: u => { try { return LOOP.test(new URL(u).hostname); } catch { return false; } },
  here: () => LOOP.test(location.hostname) || !location.hostname,
  cmd: (c, label) => `<div class="x-cmd"><code class="cmd">${esc(c)}</code><button type="button" class="x-copy" data-a="copy" data-copy="${esc(c)}" aria-label="${esc(label || t('Chép lệnh', 'Copy command'))}: ${esc(c)}">${App.ic('copy', 20)}<span>${t('Chép', 'Copy')}</span></button></div>`,
  // Which page is on screen: "home" lends its place to pairing and to the installation.
  shown: () => S.view !== 'home' ? S.view : S.session && S.session.paired === false ? 'pair' : S.status && S.status.installed === false ? 'setup' : 'home',
  disk: d => d ? (d.label || t('Ổ ', 'Disk ') + App.gb(d.size_gb)) : '?',
};
document.addEventListener('input', e => { if (e.target.dataset && 'keep' in e.target.dataset) keep[e.target.id] = e.target.value; });
App.onRender(() => { for (const el of document.querySelectorAll('#page [data-keep]')) if (!el._kept) { el._kept = true; if (keep[el.id] != null) el.value = keep[el.id]; } });

/* ---------- answers, kept in this browser until the installation has finished ---------- */
const N = 3, REVIEW = 4;                                         // 0 look at the server, 1..3 questions, 4 review
const load = k => { try { return JSON.parse(App.store.get(k)) || null; } catch { return null; } };
const save = (k, v) => App.store.set(k, JSON.stringify(v));
const W = Object.assign({ step: 0, disk: null, remote: 'tailscale', backup: null }, load('setup'));
W.step = Math.min(REVIEW, Math.max(0, W.step | 0));
let edit = false, again = false;
const put = x => { Object.assign(W, x); save('setup', W); };

const disks = () => (S.status && S.status.disks) || [];
const sys = () => disks().find(d => d.use === 'system') || null;
const idOf = d => d.use === 'system' ? 'system' : d.uuid;        // the contract: <UUID or system>
const find = id => id === 'system' ? sys() || { use: 'system', label: t('Ổ hệ thống', 'System disk'), size_gb: null, free_gb: null } : disks().find(d => d.uuid === id) || null;
const roomy = d => d.free_gb == null || d.free_gb >= 20;
const forData = () => disks().filter(d => (d.ok_for || []).includes('data')).sort((a, b) => (a.use === 'system') - (b.use === 'system') || (b.free_gb || 0) - (a.free_gb || 0));
const forBackup = () => disks().filter(d => (d.ok_for || []).includes('backup') && idOf(d) !== W.disk && d.use !== 'system').sort((a, b) => (b.free_gb || 0) - (a.free_gb || 0));
const oneDisk = () => disks().length > 0 && !disks().some(d => d.use !== 'system');

// A disk may be unplugged between two visits: an answer that no longer fits is dropped, not sent.
function settle() {
  const data = forData().filter(roomy);
  if (!data.some(d => idOf(d) === W.disk)) W.disk = data[0] ? idOf(data[0]) : null;
  if (W.backup !== 'later' && !forBackup().some(d => d.uuid === W.backup)) W.backup = forBackup()[0] ? forBackup()[0].uuid : 'later';
}
const args = () => ({ disk: W.disk, backup: W.backup, remote: W.remote });

/* ---------- where are we ---------- */
const mine = () => S.job && S.job.job && S.job.job.action === 'immich.setup' ? S.job : null;
const last = () => { const j = mine(); if (j && j.job.state !== 'running') return { state: j.job.state, args: j.job.args, ended_at: j.job.ended_at, title: j.result && j.result.title, detail: j.result && j.result.detail }; return j ? null : load('setup-last'); };
function phase() {
  const j = mine();
  if (j && j.job.state === 'running') return 'run';
  if (App.store.get('setup-account') === 'todo' && S.status && S.status.installed) return 'account';
  if (!S.status) return 'wait';
  const l = last();
  if (l && l.state !== 'succeeded' && !again && !(S.status.installed && !j)) return l.state === 'needs_reboot' ? 'reboot' : 'failed';
  return S.status.installed ? 'installed' : 'ask';
}
// "Now" of the server minus its uptime is when it started. Only a start after the job ended counts as the restart we wait for.
const rebooted = l => { const s = S.status; return !!(s && s.host && s.host.uptime_s != null && l && l.ended_at && s.measured_at - s.host.uptime_s > l.ended_at - 5); };

/* ---------- the machine, measured ---------- */
function checks() {
  const s = S.status, h = s.host || {}, m = s.metrics || {}, sd = sys(), free = m.disk_free_gb != null ? m.disk_free_gb : sd && sd.free_gb, ram = m.ram_total_gb != null ? m.ram_total_gb : h.ram_gb, other = disks().filter(d => d.use !== 'system').length;
  const c = [];
  const os = String(h.os || '');
  c.push(!os ? ['none', t('Hệ điều hành', 'Operating system'), t('Không đo được', 'Couldn\'t be checked')] : /^Ubuntu 24\.04/.test(os) ? ['ok', os, t('Đúng bản công cụ hỗ trợ', 'Supported')] : ['stop', os, t('Công cụ chỉ cài được trên Ubuntu 24.04', 'This tool only installs on Ubuntu 24.04')]);
  c.push(ram == null ? ['none', t('Bộ nhớ', 'Memory'), t('Không đo được', 'Couldn\'t be checked')] : [ram >= 5.5 ? 'ok' : 'warn', t(`Bộ nhớ ${App.num(ram)} GB`, `${App.num(ram)} GB memory`), ram >= 5.5 ? t('Immich cần từ 6 GB', 'Immich needs 6 GB or more') : t('Immich cần từ 6 GB, máy có thể chậm hoặc tự dừng', 'Immich needs 6 GB. It may be slow or stop.')]);
  c.push(h.cpus == null ? ['none', t('Bộ xử lý', 'Processor'), t('Không đo được', 'Couldn\'t be checked')] : [h.cpus >= 2 ? 'ok' : 'warn', t(`${h.cpus} nhân xử lý`, `${h.cpus} processor cores`), t('Immich cần từ 2 nhân', 'Immich needs 2 or more')]);
  c.push(free == null ? ['none', t('Ổ hệ thống', 'System disk'), t('Không đo được', 'Couldn\'t be checked')] : [free >= 20 ? 'ok' : 'warn', t(`Ổ hệ thống còn ${App.gb(free)}`, `${App.gb(free)} free on the system disk`), free >= 20 ? t('Đủ chỗ cho Immich', 'Enough space for Immich') : t('Cần ít nhất 20 GB trống', 'At least 20 GB of free space is needed')]);
  c.push(!disks().length ? ['none', t('Các ổ khác', 'Other disks'), t('Không đo được', 'Couldn\'t be checked')] : other ? ['ok', t(`Có ${other} ổ khác`, `${other} other ${other > 1 ? 'disks' : 'disk'}`), t('Ảnh và bản sao lưu nằm riêng được', 'Photos and backups can go on separate disks')] : ['warn', t('Máy chỉ có một ổ', 'Only one disk'), t('Nên cắm thêm một ổ để sao lưu', 'Plug in a second one for backups')]);
  return c;
}
const MARK = { ok: ['check', 'đạt', 'done'], warn: ['alert', 'nên xem', 'needs attention'], stop: ['alert', 'không đạt', 'failed'], none: ['wait', 'không rõ', 'unknown'] };

/* ---------- pieces of the questions ---------- */
const HEAD = {
  0: () => [t('Cài Immich lên máy này', 'Install Immich on this server'), t('Ba câu hỏi, rồi máy tự làm phần còn lại.', 'Answer three questions and the server does the rest.')],
  1: () => [t('Ảnh sẽ nằm ở ổ nào?', 'Where should your photos go?'), t('Chọn ổ lớn nhất và luôn cắm vào máy.', 'Pick the biggest disk that\'s always connected.')],
  2: () => [t('Xem ảnh khi ra khỏi nhà?', 'View your photos away from home?'), t('Đi qua Tailscale, chỉ thiết bị của bạn vào được.', 'With Tailscale, only your own devices can connect.')],
  3: () => [t('Giữ bản sao lưu ở đâu?', 'Where should backups go?'), t('Phải là ổ khác với ổ chứa ảnh.', 'It must be a different disk from your photos.')],
  4: () => [t('Xem lại rồi cài', 'Review and install'), t('Máy chưa đổi gì cho tới khi bạn bấm Cài.', 'Nothing changes until you press Install.')],
};
const opt = (name, value, on, title, sub, side = '', off = false) => `<li><label class="su-opt${off ? ' off' : ''}"><input type="radio" name="su-${name}" id="su-${name}-${esc(value)}" value="${esc(value)}" ${on ? 'checked' : ''} ${off ? 'disabled' : ''}><span class="su-dot" aria-hidden="true"></span><span class="su-txt"><strong>${title}</strong><span>${sub}</span></span>${side ? `<span class="su-side">${side}</span>` : ''}</label></li>`;
const field = (legend, body) => `<fieldset class="su-q"><legend class="sr">${legend}</legend><ul class="rowlist">${body}</ul></fieldset>`;
const nav = (label = t('Tiếp tục', 'Continue'), ok = true) => `<div class="acts su-nav"><button type="button" class="btn" id="su-next" data-a="setup.next" ${ok ? '' : 'disabled'}>${label}</button><button type="button" class="btn line" id="su-back" data-a="setup.back">${edit ? t('Bỏ qua', 'Cancel') : t('Quay lại', 'Back')}</button></div>`;
const step = n => `<p class="su-count">${t(`Câu ${n} trong ${N}`, `Question ${n} of ${N}`)}</p><div class="su-bar" aria-hidden="true">${Array.from({ length: N }, (_, i) => `<i class="${i < n ? 'on' : ''}"></i>`).join('')}</div>`;
const photos = gb => gb == null ? '' : t(`Chừng ${App.num(Math.round(gb / 5 * 1000 / 1000) * 1000)} ảnh, tính 5 MB mỗi ảnh`, `Roughly ${App.num(Math.round(gb / 5) * 1000)} photos at 5 MB each`);
const rescan = () => `<button type="button" class="x-link" id="su-rescan" data-a="setup.rescan">${App.ic('refresh', 20)}${t('Vừa cắm thêm ổ? Quét lại', 'Plugged in another disk? Scan again')}</button>`;

const PAGES = {
  0() {
    const c = checks(), stop = c.some(x => x[0] === 'stop');
    return `<h2>${t('Máy này có gì', 'About this server')}</h2><ul class="rowlist su-checks">${c.map(([k, a, b]) => `<li class="is-${k}">${App.ic(MARK[k][0], 22)}<div><strong>${esc(a)}</strong><span>${esc(b)}</span></div><span class="sr">${t(MARK[k][1], MARK[k][2])}</span></li>`).join('')}</ul>
      ${stop ? `<p class="su-note stop">${t('Chưa cài được trên máy này. Chưa có gì bị thay đổi.', 'Immich can\'t be installed on this server. Nothing was changed.')}</p>` : `<p class="dim">${t('Máy cần có Internet để tải Immich. Dừng lúc nào cũng được, lần sau mở lại trang sẽ hỏi tiếp từ chỗ cũ.', 'The server needs internet access to download Immich. You can stop at any time and pick up where you left off.')}</p>`}
      <div class="acts su-nav"><button type="button" class="btn" id="su-next" data-a="setup.next" ${stop ? 'disabled' : ''}>${t('Bắt đầu', 'Start')}</button><button type="button" class="btn line" id="su-rescan" data-a="setup.rescan">${t('Đo lại', 'Check again')}</button></div>`;
  },
  1() {
    const list = forData(), best = list.find(roomy), used = disks().filter(d => !(d.ok_for || []).includes('data'));
    if (!list.length) return `${step(1)}<h2>${t('Chưa có ổ nào dùng được', 'No suitable disk yet')}</h2><p class="dim">${t('Trang này chỉ dùng ổ đã định dạng cho Linux và không tự định dạng ổ nào, để không xoá nhầm dữ liệu. Chuẩn bị ổ bằng công cụ trên máy chủ:', 'This page only uses disks already formatted for Linux. It never formats a disk, so nothing gets erased by mistake. Prepare the disk with the tool on the server:')}</p>${K.cmd('sudo izz-immich')}${rescan()}${nav(undefined, false)}`;
    return step(1) + field(t('Ảnh sẽ nằm ở ổ nào?', 'Where should your photos go?'), list.map(d => {
      const isSys = d.use === 'system', ok = roomy(d);
      const sub = !ok ? t('Còn dưới 20 GB, không đủ để cài', 'Less than 20 GB free. Not enough space.') : (d === best && !isSys ? t('Nên chọn. Ubuntu hỏng thì ảnh vẫn còn trên ổ này.', 'Recommended. If Ubuntu breaks, your photos are still safe on this disk.') : isSys ? t('Ổ đang chạy Ubuntu. Cài lại máy thì phải chép ảnh ra trước.', 'Ubuntu runs on this disk. If you ever reinstall it, you\'ll have to copy your photos off first.') : photos(d.free_gb));
      return opt('disk', idOf(d), idOf(d) === W.disk, esc(K.disk(d)), sub, d.free_gb == null ? t('không rõ', 'unknown') : t(`trống ${App.gb(d.free_gb)}`, `${App.gb(d.free_gb)} free`), !ok);
    }).join('')) + (used.length ? `<details class="su-more"><summary>${t(`${used.length} ổ không chọn được, vì sao?`, `${used.length} disk${used.length > 1 ? 's' : ''} not offered, why?`)}</summary><ul>${used.map(d => `<li><strong>${esc(K.disk(d))}</strong> ${d.use === 'backup' ? t('đang giữ bản sao lưu', 'holds the backup') : (d.ok_for || []).includes('backup') ? t('hợp để sao lưu hơn là chứa ảnh, sẽ hỏi ở câu 3', 'better for backups, see question 3') : t(`chưa dùng được với định dạng ${esc(d.fstype || 'không rõ')}`, `unsupported format: ${esc(d.fstype || 'unknown')}`)}</li>`).join('')}</ul></details>` : '') + rescan() + nav(undefined, !!W.disk);
  },
  2: () => step(2) + field(t('Xem ảnh khi ra khỏi nhà?', 'View your photos away from home?'),
    opt('remote', 'tailscale', W.remote === 'tailscale', t('Có, qua Tailscale', 'Yes, through Tailscale'), t('Nên chọn. Không mở cổng nào ra Internet. Bạn sẽ đăng nhập Tailscale một lần trong lúc cài.', 'Recommended. Nothing is opened to the internet. You sign in to Tailscale once during setup.')) +
    opt('remote', 'none', W.remote !== 'tailscale', t('Chưa cần', 'Not now'), t('Bật sau được, trong Thiết lập.', 'You can turn it on later in Settings.'))) + nav(),
  3() {
    const list = forBackup(), data = find(W.disk);
    return step(3) + field(t('Giữ bản sao lưu ở đâu?', 'Where should backups go?'), list.map((d, i) => {
      const small = data && data.size_gb && d.size_gb && W.disk !== 'system' && d.free_gb != null && d.free_gb < data.size_gb * 0.5;
      return opt('backup', d.uuid, W.backup === d.uuid, esc(K.disk(d)), (small ? t('Nhỏ hơn nhiều so với ổ ảnh, có thể đầy trước.', 'Much smaller than your photo disk. It may fill up first.') : t('Tự chép mỗi đêm. Không xoá gì đang có trên ổ.', 'Backs up every night. Nothing on the disk is deleted.')), d.free_gb == null ? t('không rõ', 'unknown') : t(`trống ${App.gb(d.free_gb)}`, `${App.gb(d.free_gb)} free`));
    }).join('') + opt('backup', 'later', W.backup === 'later', t('Để sau', 'Later'), t('Bật lại trong mục Sao lưu. Trang chính sẽ nhắc cho tới khi bật.', 'You can turn it on under Backup. We\'ll remind you until you do.')))
      + (W.backup === 'later' ? `<p class="su-note warn">${App.ic('alert', 22)}<span>${oneDisk() || !list.length ? t('Hiện máy chỉ có một ổ dùng được. Ổ này hỏng là mất ảnh. Cắm thêm một ổ khi có thể.', 'There\'s only one usable disk right now. If it fails, your photos are gone. Add another disk when you can.') : t('Chưa sao lưu thì mỗi tấm ảnh chỉ có một bản. Hỏng ổ là mất ảnh.', 'Without a backup, there\'s only one copy of every photo. If the disk fails, they\'re gone.')}</span></p>` : '') + rescan() + nav(t('Xem lại', 'Review'));
  },
  4() {
    const d = find(W.disk), b = W.backup === 'later' ? null : find(W.backup);
    const rows = [[1, t('Ảnh', 'Photos'), d ? esc(K.disk(d)) : t('Chưa chọn được ổ', 'No disk chosen')], [2, t('Xem từ xa', 'Remote access'), W.remote === 'tailscale' ? 'Tailscale' : t('Chưa bật', 'Off')], [3, t('Sao lưu', 'Backup'), b ? esc(K.disk(b)) + t(', mỗi đêm', ', nightly') : t('Để sau', 'Later')]];
    const pin = S.session && S.session.pin_set === false;
    return `<h2>${t('Ba câu trả lời của bạn', 'Your three answers')}</h2><ul class="rowlist su-review">${rows.map(([n, k, v]) => `<li><div><span>${k}</span><strong>${v}</strong></div><button type="button" class="x-link" id="su-edit-${n}" data-a="setup.edit:${n}" aria-label="${t('Đổi', 'Change')}: ${k}">${t('Đổi', 'Change')}</button></li>`).join('')}</ul>
      ${b ? '' : `<p class="su-note warn">${App.ic('alert', 22)}<span>${t('Chưa có sao lưu. Hỏng ổ là mất ảnh.', 'No backup yet. If the disk fails, your photos are gone.')}</span></p>`}
      <p class="dim">${t('Không ổ nào bị định dạng.', 'No disk will be formatted.')}</p>
      ${pin ? `<div class="su-pin"><h2>${t('Đặt mã PIN trước khi cài', 'Set a PIN before installing')}</h2>${App.kit.pinForm(false)}</div><div class="acts su-nav"><button type="button" class="btn line" id="su-back" data-a="setup.back">${t('Quay lại', 'Back')}</button></div>`
        : `<div class="acts su-nav"><button type="button" class="btn" id="su-go" data-a="setup.install" ${d && !App.busy() ? '' : 'disabled'}>${t('Cài Immich', 'Install Immich')}</button><button type="button" class="btn line" id="su-back" data-a="setup.back">${t('Quay lại', 'Back')}</button></div>`}
      ${App.busy() ? `<p class="dim">${t('Đang có việc khác chạy trên máy. Đợi xong rồi cài.', 'Something else is running. You can install when it\'s done.')}</p>` : ''}`;
  },
};

/* ---------- progress ---------- */
function steps(j) {
  const word = { ok: t('đã kiểm', 'done'), run: t('đang làm', 'working'), fail: t('không đạt', 'failed'), todo: t('chờ', 'waiting') };
  return `<ol class="su-steps">${j.steps.map(s => {
    const p = j.progress[s.id], pct = p && p.total ? Math.min(100, Math.round(p.done / p.total * 100)) : null, run = s.state === 'run';
    return `<li class="is-${s.state}" ${run ? 'aria-current="step"' : ''}><span class="su-ic">${s.state === 'ok' ? App.ic('check', 20) : s.state === 'fail' ? App.ic('alert', 20) : ''}</span><div><strong>${esc(App.T(s.title))}</strong><span>${esc(App.T(s.check))}</span>${run && pct != null ? `<span class="su-prog" role="progressbar" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${pct}" aria-label="${esc(App.T(s.title))}"><i data-w="${pct}"></i></span><span class="su-amt">${App.num(p.done, 1)} / ${App.num(p.total, 1)} ${esc(p.unit || '')}</span>` : ''}</div><span class="sr">${word[s.state] || ''}</span>${j.noReturn === s.id ? `<p class="su-nr">${t('Từ bước này không dừng được nữa.', 'This can\'t be stopped from here on.')}</p>` : ''}</li>`;
  }).join('')}</ol>`;
}
const techLog = j => S.tech && j && j.log.length ? `<details class="su-more"><summary>${t('Dữ liệu thô', 'Raw output')}</summary><pre tabindex="0">${esc(j.log.slice(-60).join('\n'))}</pre></details>` : '';
function signIn(j) {
  const l = j.links[j.links.length - 1], u = l && K.url(l.url); if (!u) return '';
  // The link belongs to the step that sent it. Once that step is checked there is nothing left to sign in to.
  const at = j.events.indexOf(l), owner = j.events.slice(0, at).reverse().find(e => e.type === 'step' && e.state === 'run'), st = owner && j.steps.find(s => s.id === owner.id);
  if (st && st.state !== 'run') return '';
  return `<section class="su-you"><h2>${t('Đến lượt bạn', 'Your turn')}</h2><p>${esc(App.T(l.title))}. ${t('Máy đang chờ. Mở trên máy này, hoặc quét bằng điện thoại.', 'The server is waiting for you. Open the page here, or scan the code with your phone.')}</p><div class="su-you-in"><a class="btn" id="su-link" href="${esc(u)}" target="_blank" rel="noopener noreferrer">${t('Mở trang đăng nhập', 'Open the sign-in page')}</a>${K.qr(u, t('Mã QR của trang đăng nhập', 'QR code of the sign-in page'))}</div></section>`;
}
const cont = l => `<button type="button" class="btn fix" id="su-continue" data-a="setup.continue" ${App.busy() || S.offline ? 'disabled' : ''}>${l || t('Tiếp tục cài', 'Continue the installation')}</button>`;

const VIEW = {
  wait: () => `<p class="x-wait" role="status">${t('Đang đo máy lần đầu. Mất chừng 30 giây.', 'Checking the server for the first time. This takes about 30 seconds.')}</p>`,
  ask() { settle(); return PAGES[W.step](); },
  run() { const j = mine(); return signIn(j) + `<h2>${t('Từng bước', 'Step by step')}</h2>` + steps(j) + `<p class="dim">${t('Đóng trang này cũng được. Máy vẫn làm tiếp, mở lại sẽ thấy đúng chỗ.', 'You can close this page. The server keeps going, and you\'ll see the current step when you come back.')}</p>` + techLog(j); },
  failed() {
    const l = last(), j = mine(), bad = j && j.steps.find(s => s.state === 'fail');
    return `<h2>${esc(App.T(l.title)) || t('Chưa cài xong', 'Installation isn\'t finished')}</h2>${l.detail ? `<p>${esc(App.T(l.detail))}</p>` : ''}
      <p class="dim">${bad ? t(`Dừng ở bước: ${esc(App.T(bad.title))}. `, `Stopped at: ${esc(App.T(bad.title))}. `) : ''}${t('Các bước đã xong vẫn còn đó. Bấm tiếp tục, máy kiểm tra lại từ đầu và chỉ làm phần còn thiếu.', 'Completed steps are kept. When you continue, the server only does what\'s missing.')}</p>
      <div class="acts su-nav">${cont()}<button type="button" class="btn line" id="su-again" data-a="setup.again">${t('Xem lại câu trả lời', 'Review the answers')}</button></div>${j ? steps(j) + techLog(j) : ''}`;
  },
  reboot() {
    const l = last(), done = rebooted(l);
    if (done) return `<h2>${t('Còn một đoạn nữa', 'Almost there')}</h2><p>${t('Máy đã bật lại. Bấm tiếp tục để cài nốt.', 'The server is back. Continue to finish installing.')}</p><div class="acts su-nav">${cont()}</div>${mine() ? steps(mine()) : ''}`;
    return `<h2>${esc(App.T(l.title)) || t('Cần khởi động lại một lần', 'One restart needed')}</h2><p>${esc(App.T(l.detail)) || t('Phần vừa cài chỉ chạy sau khi máy khởi động lại, thường là driver card đồ hoạ.', 'Something that was just installed, usually the graphics driver, needs a restart to work.')}</p>
      <ol class="su-how"><li><strong>${t('Chạy lệnh này trên máy chủ', 'Run this on the server')}</strong>${K.cmd('sudo reboot')}</li><li><strong>${t('Đợi vài phút', 'Wait a few minutes')}</strong><span>${K.here() ? t('Cửa sổ nối tới máy chủ sẽ bị ngắt. Khi máy bật lại, mở cửa sổ đó như lúc đầu.', 'Your connection to the server will close. When the server is back, connect again the same way.') : t('Trang này tự chờ và nối lại.', 'This page reconnects by itself.')}</span></li><li><strong>${t('Bấm tiếp tục ở đây', 'Continue here')}</strong><span>${t('Nút dưới đây dùng được khi trang thấy máy đã bật lại.', 'The button below turns on once the server has restarted.')}</span></li></ol>
      <div class="acts su-nav"><button type="button" class="btn" id="su-continue" data-a="setup.continue" disabled>${t('Tiếp tục cài', 'Continue the installation')}</button><button type="button" class="btn line" id="su-force" data-a="setup.continue">${t('Tôi đã khởi động lại rồi', 'I have already restarted it')}</button></div>`;
  },
  account() {
    const l = (S.status.links || []).find(x => x.id === 'immich'), u = l && K.url(l.url), odd = App.issue('DB_LOOKS_EMPTY'), later = !(S.status.backup && S.status.backup.enabled);
    // An empty-looking database on a server that held photos means a problem, not a new start.
    if (odd) return `<h2>${t('Khoan tạo tài khoản', 'Don\'t create an account yet')}</h2><p>${esc(App.T(odd.why || odd.summary))}</p><div class="acts su-nav"><button type="button" class="btn fix" id="su-odd" data-a="setup.home">${t('Xem vấn đề này', 'See this problem')}</button></div>`;
    return `<h2>${t('Tạo tài khoản đầu tiên ngay', 'Create the first account now')}</h2><p>${t('Ai đăng ký trước trong Immich sẽ là người quản trị. Hãy là bạn, trước khi đưa địa chỉ cho ai khác.', 'Whoever signs up first becomes the Immich administrator. Make sure that\'s you before you share the address.')}</p>
      <div class="acts su-nav">${u ? `<a class="btn" id="su-open" href="${esc(u)}" target="_blank" rel="noopener noreferrer">${App.ic('open', 20)}${t('Mở Immich để tạo tài khoản', 'Open Immich and sign up')}</a>` : ''}<button type="button" class="btn line" id="su-made" data-a="setup.made">${t('Tôi đã tạo xong', 'Done, I\'ve signed up')}</button></div>
      ${u ? `<p class="dim"><span class="su-addr">${esc(u.replace(/\/$/, ''))}</span></p>` : `<p class="su-note warn">${App.ic('alert', 22)}<span>${t('Chưa đọc được địa chỉ của Immich. Đo lại sau ít giây, hoặc mở', 'The Immich address isn\'t known yet. Check again in a few seconds, or open')} <code>http://localhost:${esc((S.status.immich && S.status.immich.port) || 2283)}</code></span></p>`}
      <h2>${t('Sau đó', 'Next')}</h2><ul class="rowlist su-next">
      ${later ? `<li><button type="button" class="x-row" id="su-bk" data-a="go:backup">${App.ic('backup', 24)}<span><strong>${t('Bật sao lưu hằng đêm', 'Turn on nightly backup')}</strong><span>${t('Bạn đã chọn để sau. Ảnh đang chỉ có một bản.', 'You skipped this earlier. There\'s only one copy of your photos.')}</span></span>${App.ic('right', 20)}</button></li>` : ''}
      <li><button type="button" class="x-row" id="su-ph" data-a="setup.phone">${App.ic('phone', 24)}<span><strong>${t('Nối điện thoại', 'Connect your phone')}</strong><span>${t('Quét địa chỉ bằng máy ảnh điện thoại.', 'Scan the address with your phone\'s camera.')}</span></span>${App.ic('right', 20)}</button></li></ul>`;
  },
  installed: () => `<h2>${t('Immich đã có trên máy này', 'Immich is already on this server')}</h2><p class="dim">${t('Không cần cài lại. Đổi cách truy cập, sao lưu và thiết bị trong Thiết lập.', 'There\'s no need to install it again. You can manage remote access, backups and devices in Settings.')}</p><div class="acts su-nav"><button type="button" class="btn" id="su-set" data-a="go:settings">${t('Mở Thiết lập', 'Open Settings')}</button><button type="button" class="btn line" id="su-home" data-a="go:home">${t('Về trang chính', 'Back to the main page')}</button></div>`,
};
const TITLE = {
  wait: () => [t('Đang xem máy này có gì', 'Checking this server'), ''],
  ask: () => HEAD[W.step](),
  run: () => { const s = mine().steps.find(x => x.state === 'run'); return [t('Đang cài Immich', 'Installing Immich'), s ? App.T(s.title) : t('Đang chuẩn bị', 'Getting ready')]; },
  failed: () => [last().state === 'interrupted' ? t('Việc cài bị ngắt', 'The installation was interrupted') : last().state === 'verify_failed' ? t('Đã cài, chưa đạt khi kiểm tra', 'Installed, but the final check failed') : t('Chưa cài xong', 'Not installed yet'), t('Bấm tiếp tục, không cần làm lại từ đầu.', 'Press Continue. You won\'t have to start over.')],
  reboot: () => rebooted(last()) ? [t('Máy đã khởi động lại', 'The server has restarted'), ''] : [t('Khởi động lại rồi cài tiếp', 'Restart to continue'), ''],
  account: () => [t('Immich đã chạy', 'Immich is running'), t('Còn một việc cho bạn.', 'There\'s one thing left for you to do.')],
  installed: () => [t('Immich đã cài xong', 'Immich is installed'), ''],
};
const LOOK = { 0: null, 1: 'disk', 2: 'phone', 3: 'backup', 4: null };

App.view('setup', {
  title: () => t('Cài đặt', 'Setup'),
  render: () => `<div class="x-page su" data-phase="${phase()}">${VIEW[phase()]()}</div>`,
  head: () => TITLE[phase()](),
  // The overview gives its place to this page while something here is waiting for the reader.
  holds: () => ['run', 'failed', 'reboot', 'account'].includes(phase()),
});

/* ---------- the machine follows the questions and lights up while it is being built ---------- */
const PARTS = ['disk', 'immich', 'net', 'phone', 'backup'];
const PART_OF = [[/^fin|check|verify/, []], [/tailscale|serve|remote|tunnel|^ts$|net/, ['net', 'phone']], [/backup|dump|copy|^bk|timer/, ['backup']], [/disk|mount|fstab|folder|^data/, ['disk']]];
function lit(j) {
  // A part is lit when every step that builds it has been checked. Steps that name no part belong to Immich itself.
  const by = {}; for (const s of j.steps) { const m = PART_OF.find(([re]) => re.test(String(s.id).toLowerCase())); for (const p of m ? m[1] : ['immich']) (by[p] = by[p] || []).push(s.state === 'ok'); }
  const on = PARTS.filter(p => by[p] && by[p].every(Boolean));
  if (!by.disk && j.steps.some(s => s.state === 'ok')) on.push('disk');   // no step of its own: the disk is in use from the first download
  return on;
}
let looked = '';
App.onRender(() => {
  const on = K.shown() === 'setup', ph = on ? phase() : '';
  document.documentElement.dataset.build = ph === 'run' ? '1' : '';
  // Widths go through the CSSOM: the page may be served with a policy that blocks style attributes.
  for (const el of document.querySelectorAll('.su-prog i')) if (el.style.width !== el.dataset.w + '%') el.style.width = el.dataset.w + '%';
  const now = mine(), l = now && now.job.state !== 'succeeded' && S.status && !S.status.installed ? lit(now) : null;
  if (App.scene && String(App.scene.lit) !== String(l)) { App.scene.lit = l; App.render(); }
  const key = on ? ph + (ph === 'ask' ? W.step : '') + S.view : '';
  if (key !== looked) { looked = key; if (on) App.select(ph === 'ask' ? LOOK[W.step] : null); }
  const cur = mine();
  if (cur && cur.job.state !== 'running' && cur._seen !== cur.job.state) {
    cur._seen = cur.job.state; again = false;
    if (cur.job.state === 'succeeded') { App.store.set('setup-account', 'todo'); save('setup-last', null); put({ step: 0 }); } else save('setup-last', last());
    App.render();
  }
});
// The account step is a security matter: a server without an administrator is open to whoever comes first. Bring it back once per visit.
let reminded = false;
App.onRender(() => { if (reminded || !S.status || !S.session) return; reminded = true; if (S.status.installed === false) App.store.set('setup-account', ''); else if (App.store.get('setup-account') === 'todo' && S.view === 'home' && S.session.paired !== false) App.go('setup'); });

/* ---------- events ---------- */
const goto = n => { put({ step: n }); if (S.view !== 'setup') App.go('setup'); else App.render(); const p = App.$('#page'); if (p) p.scrollTop = 0; App.say(HEAD[n]()[0]); };
document.addEventListener('change', e => { const m = /^su-(disk|remote|backup)$/.exec(e.target.name || ''); if (m) { put({ [m[1]]: e.target.value }); App.render(); } });
App.on('setup.next', () => { const n = edit ? REVIEW : W.step + 1; edit = false; goto(Math.min(REVIEW, n)); });
App.on('setup.back', () => { const n = edit ? REVIEW : W.step - 1; edit = false; goto(Math.max(0, n)); });
App.on('setup.edit', n => { edit = true; goto(+n); });
App.on('setup.again', () => { again = true; goto(REVIEW); });
App.on('setup.rescan', async () => { try { await App.data.refresh(); App.toast(t(`Đã đo lại, thấy ${disks().length} ổ.`, `Checked again. ${disks().length === 1 ? '1 disk' : disks().length + ' disks'} found.`)); } catch (e) { App.toast(K.err(e)); } });
App.on('setup.install', () => { settle(); if (!W.disk) return App.render(); if (S.view !== 'setup') App.go('setup'); App.start('immich.setup', args()); });
App.on('setup.continue', () => { const l = last(); settle(); App.start('immich.setup', (l && l.args && l.args.disk) ? l.args : args()); });
App.on('setup.made', () => { App.store.set('setup-account', ''); if (App.data.adminCreated) App.data.adminCreated(); App.toast(t('Xong. Máy đã sẵn sàng nhận ảnh.', 'All done. Your server is ready for photos.')); App.go('home'); });
App.on('setup.home', () => { App.store.set('setup-account', ''); App.go('home'); });
App.on('setup.phone', () => { if (App.settingsOpen) App.settingsOpen('remote'); App.go('settings'); });
})();

/* Pairing a device with the one-time code. The PIN is set at the terminal of the server, never here. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, esc = App.esc, K = App.kit;
const F = { busy: false, err: '', bad: '' };

const guess = () => {
  const u = navigator.userAgent, m = /iPhone/.test(u) ? 'iPhone' : /iPad/.test(u) ? 'iPad' : /Android/.test(u) ? (/Mobile/.test(u) ? t('Điện thoại Android', 'Android phone') : t('Máy tính bảng Android', 'Android tablet')) : /Windows/.test(u) ? t('Máy tính Windows', 'Windows computer') : /Mac OS/.test(u) ? t('Máy Mac', 'Mac') : /Linux/.test(u) ? t('Máy tính Linux', 'Linux computer') : '';
  return m;
};

/* What went wrong with the code. The server's own text is the fallback for codes this page does not know. */
function why(e) {
  const c = String((e && e.code) || '');
  if (/EXPIR/.test(c)) return t('Mã đã hết hạn sau 10 phút. Chạy lại lệnh ở trên để lấy mã mới.', 'Codes expire after 10 minutes. Run the command again to get a new one.');
  if (/CODE|PAIR/.test(c)) return t('Mã không đúng hoặc đã hết hạn. Nhập lại từng ký tự, hoặc chạy lại lệnh ở trên để lấy mã mới.', 'That code is wrong or has expired. Try again, or run the command again to get a new one.');
  if (S.offline) return t('Không nối được tới máy chủ, nên chưa ghép.', 'Can\'t reach the server, so nothing was paired.');
  return K.err(e);
}

K.pinForm = later => `<div class="pr-form" id="pin-form">
  <p>${t('Trang hỏi mã này trước những việc khó quay lại, như cài đặt và cập nhật Immich. Xem tình trạng thì không cần.', 'You\'ll be asked for it before anything that\'s hard to undo, such as installing or updating Immich. You don\'t need it just to look around.')}</p>
  <p class="dim">${t('Vì an toàn, mã PIN chỉ đặt được trên máy chủ. Chạy lệnh này rồi gõ 6 số:', 'To keep it secure, the PIN can only be set on the server. Run this command, then type 6 digits:')}</p>${K.cmd('sudo izz-immich web pin-reset')}
  <div class="acts"><button type="button" class="btn" id="pin-check" data-a="pin-check">${t('Tôi đã đặt xong', 'Done, I\'ve set it')}</button>${later ? `<button type="button" class="btn line" id="pin-later" data-a="pair.later">${t('Để sau', 'Later')}</button>` : ''}</div></div>`;
/* True when there is a PIN now. */
K.pinCheck = async () => {
  try { if (App.data.demo || !App.data.pinCheck ? (S.session.pin_set = true) : await App.data.pinCheck()) return true; App.toast(t('Vẫn chưa thấy mã PIN trên máy chủ.', 'No PIN found on the server yet.')); }
  catch (e) { App.toast(K.err(e)); }
  return false;
};
App.on('pin-check', async () => { if (await K.pinCheck()) { if (S.view === 'pair') App.go('home'); else App.render(); } });

const step = () => S.session && S.session.paired ? (S.session.pin_set === false ? 'pin' : 'done') : 'code';
App.view('pair', {
  title: () => t('Ghép thiết bị', 'Pair this device'),
  head: () => ({ code: () => [t('Ghép thiết bị này', 'Pair this device'), t('Trang này điều khiển máy chủ ảnh ở nhà bạn. Chỉ thiết bị đã ghép mới vào được.', 'This page controls your home photo server. Only paired devices can use it.')], pin: () => [t('Đặt mã PIN', 'Set a PIN'), t('Đã ghép xong. Còn một mã để giữ những việc quan trọng.', 'You\'re paired. One last step: a PIN to protect important actions.')], done: () => [t('Thiết bị này đã ghép', 'This device is paired'), ''] })[step()](),
  render() {
    const st = step();
    if (st === 'done') return `<div class="x-page pr"><p>${t('Bạn không cần ghép lại.', 'You don\'t need to pair it again.')}</p><div class="acts"><button type="button" class="btn" id="pr-home" data-a="go:home">${t('Về trang chính', 'Go to the main page')}</button></div></div>`;
    if (st === 'pin') return `<div class="x-page pr"><h2>${t('Đặt trên máy chủ', 'Set it on the server')}</h2>${K.pinForm(true)}</div>`;
    return `<div class="x-page pr"><h2>${t('Lấy mã trên máy chủ', 'Get a code on the server')}</h2><p class="dim">${t('Chạy lệnh này trong cửa sổ đang nối tới máy chủ. Mã dùng một lần, trong 10 phút.', 'Run this in the window connected to the server. The code works once, for 10 minutes.')}</p>${K.cmd('sudo izz-immich web pair')}
      <form class="pr-form" id="pair-form" novalidate>
      <div class="field"><label for="pair-code">${t('Mã ghép', 'Pairing code')}</label><input id="pair-code" data-keep class="pr-code" autocomplete="one-time-code" autocapitalize="characters" autocorrect="off" spellcheck="false" maxlength="64" aria-describedby="pair-err" ${F.bad === 'code' ? 'aria-invalid="true"' : ''}></div>
      <div class="field"><label for="pair-name">${t('Gọi thiết bị này là', 'Name of this device')}</label><input id="pair-name" data-keep maxlength="40" autocomplete="off" aria-describedby="pair-name-hint" ${F.bad === 'name' ? 'aria-invalid="true"' : ''}></div>
      <p id="pair-name-hint" class="dim small">${t('Tên này hiện trong Nhật ký, để biết việc nào do máy nào làm.', 'The name appears in the activity log, to tell which device did what.')}</p>
      <p id="pair-err" class="pr-err" role="alert">${esc(F.err)}</p>
      <div class="acts"><button class="btn" id="pair-go" ${F.busy ? 'disabled' : ''}>${F.busy ? t('Đang ghép', 'Pairing') : t('Ghép thiết bị', 'Pair this device')}</button></div></form></div>`;
  },
});
App.onRender(() => { if (K.keep['pair-name'] == null) { K.keep['pair-name'] = guess(); const el = document.getElementById('pair-name'); if (el) el.value = K.keep['pair-name']; } });

async function pair() {
  const code = (K.keep['pair-code'] || '').replace(/\s+/g, ''), name = (K.keep['pair-name'] || '').trim();
  const no = (id, msg) => { F.bad = id; F.err = msg; App.render(); setTimeout(() => { const el = document.getElementById('pair-' + id); if (el) el.focus(); }, 30); };
  if (!code) return no('code', t('Nhập mã mà lệnh ở trên in ra.', 'Enter the code printed by the command above.'));
  if (!name) return no('name', t('Đặt một cái tên để sau này nhận ra thiết bị.', 'Give it a name, to recognise this device later.'));
  F.busy = true; F.err = F.bad = ''; App.render();
  // The PIN step lives on this page: move here first, because "home" stops showing it once the device is paired.
  if (S.view !== 'pair') App.go('pair');
  try { await App.data.pair(code, name); delete K.keep['pair-code']; F.busy = false; if (step() === 'done') App.go('home'); else App.say(t('Đã ghép. Giờ đặt mã PIN.', 'Paired. Now set a PIN.')); App.render(); }
  catch (e) { F.busy = false; no('code', why(e)); }
}
document.addEventListener('submit', e => { if (e.target.id === 'pair-form') { e.preventDefault(); if (!F.busy) pair(); } });
App.on('pair.later', () => App.go('home'));
})();

/* QR encoder (ISO 18004, byte mode, level M, versions 1 to 10). Our own code: the page must not ask the network for a picture of an address. */
App.qr = (() => {
  const ECC = [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26], BLK = [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5];
  const raw = v => { let r = (16 * v + 128) * v + 64; if (v > 1) { const a = (v / 7 | 0) + 2; r -= (25 * a - 10) * a - 55; if (v > 6) r -= 36; } return r >> 3; };
  const mul = (x, y) => { let z = 0; for (let i = 7; i >= 0; i--) { z = (z << 1) ^ ((z >>> 7) * 0x11D); z ^= ((y >>> i) & 1) * x; } return z; };
  const divisor = n => { const d = Array(n - 1).fill(0).concat(1); let root = 1; for (let i = 0; i < n; i++) { for (let j = 0; j < n; j++) { d[j] = mul(d[j], root); if (j + 1 < n) d[j] ^= d[j + 1]; } root = mul(root, 2); } return d; };
  const remainder = (data, div) => { const r = div.map(() => 0); for (const b of data) { const f = b ^ r.shift(); r.push(0); div.forEach((c, i) => { r[i] ^= mul(c, f); }); } return r; };
  const bch = (v, n, poly) => { let r = v; for (let i = 0; i < n; i++) r = (r << 1) ^ ((r >>> (n - 1)) * poly); return (v << n) | r; };
  const MASK = [(x, y) => (x + y) % 2, (x, y) => y % 2, x => x % 3, (x, y) => (x + y) % 3, (x, y) => ((x / 3 | 0) + (y / 2 | 0)) % 2,
    (x, y) => x * y % 2 + x * y % 3, (x, y) => (x * y % 2 + x * y % 3) % 2, (x, y) => ((x + y) % 2 + x * y % 3) % 2];
  const penalty = m => {
    const n = m.length; let p = 0, dark = 0;
    for (const get of [(a, b) => m[a][b], (a, b) => m[b][a]]) for (let a = 0; a < n; a++) {
      let run = 0, last = -1, bits = 0;
      for (let b = 0; b < n; b++) {
        const c = get(a, b) ? 1 : 0; if (c === last) { run++; if (run === 5) p += 3; else if (run > 5) p++; } else { last = c; run = 1; }
        bits = ((bits << 1) | c) & 0x7FF; if (b > 9 && (bits === 0x5D0 || bits === 0x05D)) p += 40;
      }
    }
    for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) { if (m[y][x]) dark++; if (x && y && m[y][x] === m[y - 1][x] && m[y][x] === m[y][x - 1] && m[y][x] === m[y - 1][x - 1]) p += 3; }
    return p + Math.floor(Math.abs(dark * 20 - n * n * 10) / (n * n)) * 10;
  };
  return text => {
    const data = [...new TextEncoder().encode(text)]; let v = 1;
    while (v <= 10 && (raw(v) - ECC[v] * BLK[v]) * 8 < 4 + (v < 10 ? 8 : 16) + data.length * 8) v++;
    if (v > 10) return null;                                    // too long: the caller shows the address as text only
    const cap = raw(v) - ECC[v] * BLK[v], bits = []; const put = (x, n) => { for (let i = n - 1; i >= 0; i--) bits.push((x >>> i) & 1); };
    put(4, 4); put(data.length, v < 10 ? 8 : 16); data.forEach(b => put(b, 8)); put(0, Math.min(4, cap * 8 - bits.length)); while (bits.length % 8) bits.push(0);
    const cw = []; for (let i = 0; i < bits.length; i += 8) cw.push(parseInt(bits.slice(i, i + 8).join(''), 2)); for (let p = 0xEC; cw.length < cap; p ^= 0xFD) cw.push(p);
    const total = raw(v), nb = BLK[v], short = nb - total % nb, len = Math.floor(total / nb) - ECC[v], div = divisor(ECC[v]), blocks = []; let k = 0;
    for (let i = 0; i < nb; i++) { const d = cw.slice(k, k += len + (i < short ? 0 : 1)); blocks.push({ d, e: remainder(d, div) }); }
    const out = []; for (let i = 0; i <= len; i++) for (const b of blocks) if (i < b.d.length) out.push(b.d[i]); for (let i = 0; i < ECC[v]; i++) for (const b of blocks) out.push(b.e[i]);
    const n = 17 + 4 * v, m = Array.from({ length: n }, () => Array(n).fill(false)), fixed = m.map(r => r.slice()); const set = (x, y, on) => { m[y][x] = !!on; fixed[y][x] = true; };
    for (let i = 0; i < n; i++) { set(6, i, i % 2 === 0); set(i, 6, i % 2 === 0); }
    for (const [cx, cy] of [[3, 3], [n - 4, 3], [3, n - 4]]) for (let dy = -4; dy <= 4; dy++) for (let dx = -4; dx <= 4; dx++) { const x = cx + dx, y = cy + dy, r = Math.max(Math.abs(dx), Math.abs(dy)); if (x >= 0 && y >= 0 && x < n && y < n) set(x, y, r !== 2 && r !== 4); }
    if (v > 1) {
      const na = (v / 7 | 0) + 2, step = Math.ceil((n - 13) / (na * 2 - 2)) * 2, pos = [6]; for (let p = n - 7; pos.length < na; p -= step) pos.splice(1, 0, p);
      pos.forEach((x, i) => pos.forEach((y, j) => { if ((!i && !j) || (!i && j === na - 1) || (i === na - 1 && !j)) return; for (let dy = -2; dy <= 2; dy++) for (let dx = -2; dx <= 2; dx++) set(x + dx, y + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1); }));
    }
    if (v > 6) { const b = bch(v, 12, 0x1F25); for (let i = 0; i < 18; i++) { const a = n - 11 + i % 3, c = i / 3 | 0, on = (b >>> i) & 1; set(a, c, on); set(c, a, on); } }
    const format = mask => {
      const f = bch(mask, 10, 0x537) ^ 0x5412, bit = i => (f >>> i) & 1;     // level M is 00, so the data is the mask number alone
      for (let i = 0; i < 6; i++) set(8, i, bit(i)); set(8, 7, bit(6)); set(8, 8, bit(7)); set(7, 8, bit(8)); for (let i = 9; i < 15; i++) set(14 - i, 8, bit(i));
      for (let i = 0; i < 8; i++) set(n - 1 - i, 8, bit(i)); for (let i = 8; i < 15; i++) set(8, n - 15 + i, bit(i)); set(8, n - 8, 1);
    };
    format(0); let i = 0;
    for (let right = n - 1; right >= 1; right -= 2) { if (right === 6) right = 5; for (let q = 0; q < n; q++) for (let j = 0; j < 2; j++) { const x = right - j, y = ((right + 1) & 2) === 0 ? n - 1 - q : q; if (!fixed[y][x] && i < out.length * 8) { m[y][x] = ((out[i >>> 3] >>> (7 - (i & 7))) & 1) === 1; i++; } } }
    const flip = k => { for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) if (!fixed[y][x] && MASK[k](x, y) === 0) m[y][x] = !m[y][x]; };
    let best = 0, low = Infinity; for (let k = 0; k < 8; k++) { format(k); flip(k); const p = penalty(m); if (p < low) { low = p; best = k; } flip(k); }
    format(best); flip(best); return m;
  };
})();

/* Settings: a list of rows with the current value, each opening its own detail. */
(() => {
'use strict';
const App = window.App, S = App.s; if (!App.kit) return;          // the QR test loads this file alone
const t = App.t, esc = App.esc, K = App.kit;

K.qr = (text, label) => {
  const m = App.qr(text); if (!m) return '';
  const n = m.length, d = m.map((r, y) => r.map((on, x) => on ? `M${x + 4} ${y + 4}h1v1h-1z` : '').join('')).join('');
  return `<svg class="x-qr" viewBox="0 0 ${n + 8} ${n + 8}" role="img" aria-label="${esc(label)}" shape-rendering="crispEdges"><path fill="#fff" d="M0 0h${n + 8}v${n + 8}H0z"/><path fill="#0B0A09" d="${d}"/></svg>`;
};

const C = { open: null, devices: null, devErr: '', devBusy: false, revoking: '', qr: 'immich' };
const unknown = () => App.unknown();
const link = id => { const l = ((S.status && S.status.links) || []).find(x => x.id === id); return l ? K.url(l.url) : ''; };
const clean = u => u.replace(/\/$/, '');
const net = () => unknown() ? 'unknown' : App.part('net').state;
const nextAt = b => { const d = new Date(b.next_at * 1000), n = new Date(); const day = d.toDateString() === n.toDateString() ? t('hôm nay', 'today') : d.toDateString() === new Date(n.getTime() + 864e5).toDateString() ? t('ngày mai', 'tomorrow') : App.date(b.next_at); return `${App.clock(b.next_at)} ${day}`; };

async function loadDevices() {
  if (C.devBusy) return; C.devBusy = true; C.devErr = '';
  try { const r = await App.data.devices(); C.devices = Array.isArray(r) ? r : (r && r.devices) || []; } catch (e) { C.devErr = K.err(e); C.devices = null; }
  C.devBusy = false; App.render();
}

/* status.telegram: { enabled, state, recipients, last_sent_at }. Absent on servers that do not report it: then nothing is claimed. */
function tele() {
  const x = !unknown() && S.status && S.status.telegram; if (!x) return { state: 'none', row: unknown() ? t('Không rõ', 'Unknown') : t('Xem cách bật', 'See how to turn it on') };
  const n = [x.recipients, x.people, x.chats].map(v => Array.isArray(v) ? v.length : v).find(Number.isFinite), people = n == null ? null : n;
  if (x.enabled === false || x.state === 'off') return { state: 'off', row: t('Chưa bật', 'Off') };
  if (x.error || (x.state && !['ok', 'on'].includes(x.state))) return { state: 'error', row: t('Có vấn đề', 'Problem') };
  return { state: 'on', people, last: x.last_sent_at, row: people == null ? t('Đang bật', 'On') : t(`Đang bật, ${people} người nhận`, `On, ${people} ${people === 1 ? 'recipient' : 'recipients'}`) };
}
const ROWS = () => {
  const b = (S.status && S.status.backup) || {}, n = net();
  return [
    ['remote', 'phone', t('Xem ảnh từ xa', 'Remote access'), n === 'unknown' ? t('Không rõ', 'Unknown') : n === 'off' ? t('Chưa bật', 'Off') : n === 'ok' ? t('Đang bật', 'On') : t('Có vấn đề', 'Problem'), 'phone'],
    ['backup', 'backup', t('Giờ sao lưu', 'Backup time'), unknown() || b.enabled == null ? t('Không rõ', 'Unknown') : !b.enabled ? t('Đang tắt', 'Off') : b.next_at ? App.clock(b.next_at) + t(' mỗi đêm', ' nightly') : t('Không rõ giờ', 'Time unknown'), 'backup'],
    ['devices', 'system', t('Thiết bị đã ghép', 'Paired devices'), C.devices ? App.num(C.devices.length) : '', null],
    ['pin', 'lock', t('Mã PIN', 'PIN'), S.session && S.session.pin_set ? t('Đã đặt', 'Set') : S.session && S.session.pin_set === false ? t('Chưa đặt', 'Not set') : t('Không rõ', 'Unknown'), null],
    ['telegram', 'send', t('Báo tin qua Telegram', 'Telegram notifications'), tele().row, null],
    ['off', 'off', t('Tắt trang điều khiển', 'Turn off this control panel'), '', null],
  ];
};

/* ---------- details ---------- */
const problems = part => App.issues().filter(i => i.part === part && i.severity !== 'info');
const probs = part => problems(part).map(i => `<p class="su-note warn">${App.ic('alert', 22)}<span><strong>${esc(App.T(i.title))}</strong>${esc(App.T(i.summary))}</span></p>`).join('') + (problems(part).length ? `<div class="acts"><button type="button" class="btn" id="set-prob" data-a="set.problem:${part}">${t('Xem cách sửa', 'See the fix')}</button></div>` : '');

function addresses() {
  const im = link('immich'), out = [];
  if (im) out.push(['immich', t('Ảnh (Immich)', 'Photos (Immich)'), im]);
  if (!K.here()) out.push(['panel', t('Trang này', 'This page'), location.origin + '/']);
  return out;
}
const DETAIL = {
  remote() {
    const st = net(), list = addresses(), pick = list.find(a => a[0] === C.qr) || list[0], private_ = pick && !K.loop(pick[2]);
    if (st === 'unknown') return `<p>${t('Không đo được Tailscale lúc này, nên không biết điện thoại có vào được hay không.', 'Tailscale couldn\'t be checked, so we don\'t know if your phone can connect.')}</p><div class="acts"><button type="button" class="btn line" id="set-again" data-a="refresh">${t('Đo lại', 'Check again')}</button></div>`;
    if (st === 'off') return `<p>${t('Hiện chỉ xem ảnh được khi nối trực tiếp tới máy chủ. Tailscale cho thiết bị của bạn vào từ bất cứ đâu mà không mở cổng nào ra Internet.', 'Right now you can only see your photos with a direct connection to the server. Tailscale lets your own devices connect from anywhere, with nothing open to the internet.')}</p>${probs('net')}<ol class="su-how"><li><strong>${t('Đăng nhập trên máy chủ', 'Sign in on the server')}</strong><span>${t('Trang sẽ hiện một liên kết để bạn đăng nhập.', 'You\'ll get a link to sign in.')}</span></li><li><strong>${t('Cài Tailscale trên điện thoại', 'Install Tailscale on your phone')}</strong><span>${t('Dùng đúng tài khoản vừa đăng nhập.', 'Sign in with the same account.')}</span></li></ol><div class="acts"><button type="button" class="btn" id="set-ts" data-a="set.start:tailscale.up" ${App.busy() ? 'disabled' : ''}>${t('Đăng nhập Tailscale', 'Sign in to Tailscale')}</button></div>`;
    const local = pick && !private_;
    return `${probs('net')}${!pick ? `<p>${t('Máy đã nối Tailscale nhưng chưa có địa chỉ riêng cho Immich.', 'Tailscale is connected, but Immich doesn\'t have a private address yet.')}</p>` : local ? `<p>${t('Địa chỉ hiện có chỉ mở được ngay trên máy chủ. Điện thoại chưa vào được.', 'The current address only works on the server itself. Your phone can\'t connect yet.')}</p><p class="su-addr">${esc(clean(pick[2]))}</p>` : `
      ${list.length > 1 ? `<div class="lg-seg" role="group" aria-label="${t('Chọn địa chỉ', 'Choose an address')}">${list.map(a => `<button type="button" id="set-qr-${a[0]}" data-a="set.qr:${a[0]}" aria-pressed="${a === pick}">${a[1]}</button>`).join('')}</div>` : ''}
      <div class="set-qr">${K.qr(clean(pick[2]), t('Mã QR của địa chỉ ', 'QR code of ') + clean(pick[2]))}<div><p>${pick[0] === 'immich' ? t('Quét bằng máy ảnh điện thoại, hoặc nhập địa chỉ này trong ứng dụng Immich.', 'Scan this with your phone\'s camera, or enter the address in the Immich app.') : t('Mở trang này trên thiết bị khác. Thiết bị mới phải ghép bằng mã trước.', 'Opens this page on another device. New devices need to be paired with a code first.')}</p><p class="dim small">${t('Điện thoại cần cài Tailscale, cùng tài khoản với máy chủ.', 'Your phone needs Tailscale, signed in to the same account as the server.')}</p></div></div>
      ${K.cmd(clean(pick[2]), t('Chép địa chỉ', 'Copy address'))}`}
      ${!pick || local ? `<div class="acts"><button type="button" class="btn" id="set-serve" data-a="set.start:tailscale.serve" ${App.busy() ? 'disabled' : ''}>${t('Tạo địa chỉ riêng cho Immich', 'Create a private address for Immich')}</button></div>` : ''}
      ${K.here() ? `<h3>${t('Mở cả trang điều khiển này trên điện thoại', 'Use this control panel on your phone too')}</h3><p class="dim">${t('Hiện trang này chỉ mở được qua cửa sổ nối trên máy tính. Muốn mở qua Tailscale, chạy trên máy chủ:', 'Right now this page only works through the connection on your computer. To open it through Tailscale, run this on the server:')}</p>${K.cmd('sudo izz-immich web tailscale')}` : ''}`;
  },
  backup() {
    const b = (S.status && S.status.backup) || {};
    if (unknown() || b.enabled == null) return `<p>${t('Không đo được lịch sao lưu lúc này.', 'Couldn\'t check the backup schedule.')}</p><div class="acts"><button type="button" class="btn line" id="set-again" data-a="refresh">${t('Đo lại', 'Check again')}</button></div>`;
    if (!b.enabled) return `<p>${t('Sao lưu đang tắt. Mỗi tấm ảnh chỉ có một bản, hỏng ổ là mất.', 'Backup is off. There\'s only one copy of every photo. If the disk fails, they\'re gone.')}</p><div class="acts"><button type="button" class="btn" id="set-bk" data-a="go:backup">${t('Bật sao lưu hằng đêm', 'Turn on nightly backup')}</button></div>`;
    return `<dl class="set-kv"><div><dt>${t('Lần tới', 'Next backup')}</dt><dd>${b.next_at ? nextAt(b) : t('Không rõ', 'Unknown')}</dd></div><div><dt>${t('Ổ sao lưu', 'Backup disk')}</dt><dd>${esc(b.disk_label || t('Không rõ', 'Unknown'))}</dd></div><div><dt>${t('Bản tốt gần nhất', 'Last good backup')}</dt><dd>${b.last_ok_at ? `${App.clock(b.last_ok_at)} ${App.date(b.last_ok_at)}` : t('Chưa có', 'None yet')}</dd></div></dl>${probs('backup')}
      <h3>${t('Đổi giờ', 'Change the time')}</h3><p class="dim">${t('Giờ sao lưu đổi trong công cụ trên máy chủ, mục Sao lưu.', 'To change the time, use the tool on the server, under Backup.')}</p>${K.cmd('sudo izz-immich')}<div class="acts"><button type="button" class="btn line" id="set-bk" data-a="go:backup">${t('Mở trang Sao lưu', 'Go to Backup')}</button></div>`;
  },
  devices() {
    const list = C.devErr ? `<p class="su-note warn" role="alert">${App.ic('alert', 22)}<span>${esc(C.devErr)}</span></p><div class="acts"><button type="button" class="btn line" id="set-devload" data-a="set.devices">${t('Đọc lại', 'Try again')}</button></div>`
      : !C.devices ? `<p class="x-wait" role="status">${t('Đang đọc danh sách', 'Loading')}</p>`
      : `<ul class="rowlist set-dev">${C.devices.map(d => `<li><div><strong>${esc(d.name || t('Chưa đặt tên', 'Unnamed device'))}</strong><span>${d.current ? t('Thiết bị bạn đang dùng', 'This device') : t('Dùng lần cuối ', 'Last used ') + `${App.clock(d.last_seen)} ${App.date(d.last_seen)}`}</span></div>${d.current ? '' : `<button type="button" class="x-link" id="set-rm-${esc(d.id)}" data-a="set.revoke:${esc(d.id)}" aria-label="${t('Gỡ', 'Remove')} ${esc(d.name)}" ${C.revoking === d.id ? 'disabled' : ''}>${C.revoking === d.id ? t('Đang gỡ', 'Removing') : t('Gỡ', 'Remove')}</button>`}</li>`).join('')}</ul>`;
    return `<p class="dim">${t('Thấy thiết bị lạ thì gỡ ngay, rồi đổi mã PIN.', 'Remove any device you don\'t recognize, then change your PIN.')}</p>${list}
      <h3>${t('Thêm thiết bị', 'Add a device')}</h3><p class="dim">${t('Mở trang này trên thiết bị mới, rồi lấy mã ghép trên máy chủ:', 'Open this page on the new device, then get a pairing code from the server:')}</p>${K.cmd('sudo izz-immich web pair')}
      <h3>${t('Rời khỏi thiết bị này', 'Sign out')}</h3><p class="dim">${t('Dùng khi cho mượn hoặc bán máy. Muốn vào lại phải ghép lại.', 'Do this before lending or selling this device. You\'ll need to pair it again to come back.')}</p><div class="acts"><button type="button" class="btn line" id="set-out" data-a="set.logout">${t('Đăng xuất ở đây', 'Sign out')}</button></div>`;
  },
  pin() {
    if (S.session && S.session.pin_set === false) return K.pinForm(false);
    return `<p>${t('Trang hỏi mã này trước khi cài đặt, cập nhật, chọn ổ sao lưu hoặc gỡ thiết bị khác. Nhập sai 5 lần thì khoá 15 phút.', 'You\'ll be asked for it before installing, updating, choosing a backup disk or removing another device. After five wrong tries, it locks for 15 minutes.')}</p><h3>${t('Đổi hoặc quên mã PIN', 'Change or reset your PIN')}</h3><p class="dim">${t('Vì an toàn, mã PIN chỉ đặt được trên máy chủ. Mã cũ còn dùng cho tới khi bạn gõ xong mã mới.', 'To keep it secure, the PIN can only be set on the server. Your old PIN works until you enter a new one.')}</p>${K.cmd('sudo izz-immich web pin-reset')}`;
  },
  telegram() {
    const x = tele(), can = `<p class="dim">${t('Bot nhắn khi có lỗi, khi sao lưu hỏng và khi mọi thứ ổn trở lại. Bạn cũng hỏi được tình trạng ngay trong Telegram. Bot chỉ xem, không sửa gì trên máy.', 'The bot messages you when something breaks, when a backup fails and when everything is fine again. You can also ask it for the current status. It can only look, never change anything.')}</p>`;
    if (x.state === 'on') return `${can}<dl class="set-kv"><div><dt>${t('Người nhận', 'Recipients')}</dt><dd>${x.people == null ? t('Không rõ', 'Unknown') : App.num(x.people)}</dd></div><div><dt>${t('Tin gần nhất', 'Last message')}</dt><dd>${x.last ? `${App.clock(x.last)} ${App.date(x.last)}` : t('Chưa có', 'None yet')}</dd></div></dl>
      <h3>${t('Gửi thử một tin', 'Send a test message')}</h3>${K.cmd('sudo izz-immich telegram test')}<h3>${t('Thêm người nhận', 'Add someone')}</h3>${K.cmd('sudo izz-immich telegram setup')}<h3>${t('Tắt báo tin', 'Turn notifications off')}</h3>${K.cmd('sudo izz-immich telegram off')}`;
    if (x.state === 'error') return `<p class="su-note warn">${App.ic('alert', 22)}<span><strong>${t('Bot đang không gửi được tin', 'The bot can’t send messages right now')}</strong>${t('Xem lý do bằng lệnh dưới, chạy trên máy chủ.', 'Run this on the server to see why.')}</span></p>${K.cmd('sudo izz-immich telegram status')}<h3>${t('Nối lại từ đầu', 'Set it up again')}</h3>${K.cmd('sudo izz-immich telegram setup')}`;
    return `${can}<h3>${t('Cách bật', 'How to turn it on')}</h3><p class="dim">${t('Chạy lệnh này trên máy chủ rồi làm theo hướng dẫn, mất khoảng 3 phút:', 'Run this on the server and follow the steps. It takes about 3 minutes:')}</p>${K.cmd('sudo izz-immich telegram setup')}
      <p class="x-note">${t('Vì an toàn, trang này không nhận mã của bot. Nội dung tin đi qua máy chủ của Telegram.', 'To keep it secure, the bot token is never entered on this page. Messages pass through Telegram’s servers.')}</p>`;
  },
  off: () => `<p>${t('Lệnh này tắt trang điều khiển ngay. Immich, ảnh và lịch sao lưu vẫn chạy như thường.', 'This turns off the control panel right away. Immich and your nightly backups keep running.')}</p>${K.cmd('sudo izz-immich web off')}<h3>${t('Bật lại', 'Turn it on again')}</h3>${K.cmd('sudo izz-immich web on')}<p class="dim">${t('Tắt rồi thì trang này không mở được nữa, nên hãy chép lệnh bật lại trước.', 'You won\'t be able to open this page once it\'s off, so copy this command first.')}</p>`,
};

App.view('settings', {
  title: () => t('Thiết lập', 'Settings'),
  sub: () => C.open,
  enter: id => { C.open = id || null; S.sel = PART[C.open] || null; },
  back: () => C.open ? ['set-back', 'set.open:', t('Thiết lập', 'Settings')] : null,
  render() {
    const rows = ROWS(), cur = rows.find(r => r[0] === C.open);
    if (cur) return `<div class="x-page set"><h2 id="set-h" tabindex="-1">${cur[2]}</h2>${DETAIL[cur[0]]()}</div>`;
    return `<div class="x-page set"><ul class="rowlist">
      ${S.status && S.status.installed === false ? `<li><button type="button" class="x-row" id="set-r-setup" data-a="go:setup">${App.ic('immich', 24)}<span><strong>${t('Cài Immich', 'Install Immich')}</strong><span>${t('Chưa cài', 'Not installed')}</span></span>${App.ic('right', 20)}</button></li>` : ''}
      ${rows.map(([id, ic, name, val]) => `<li><button type="button" class="x-row" id="set-r-${id}" data-a="set.open:${id}">${App.ic(ic, 24)}<span><strong>${name}</strong>${val ? `<span>${val}</span>` : ''}</span>${App.ic('right', 20)}</button></li>`).join('')}
      <li class="set-in"><span>${t('Ngôn ngữ', 'Language')}</span><div class="lg-seg" role="group" aria-label="${t('Ngôn ngữ', 'Language')}">${[['vi', 'Tiếng Việt'], ['en', 'English']].map(([l, n]) => `<button type="button" id="set-l-${l}" lang="${l}" data-a="set.lang:${l}" aria-pressed="${S.lang === l}">${n}</button>`).join('')}</div></li>
      <li class="set-in"><span id="set-tl"><strong>${t('Chi tiết kỹ thuật', 'Technical details')}</strong><span>${t('Hiện thêm dữ liệu thô khi xem vấn đề', 'Show raw data with each problem')}</span></span><button type="button" role="switch" class="set-sw" id="set-tech" data-a="tech" aria-checked="${!!S.tech}" aria-labelledby="set-tl"><i></i></button></li></ul>
      <p class="faint small">izz-immich ${esc((S.status && S.status.tool_version) || '')}</p></div>`;
  },
});
App.onRender(() => { if (S.view === 'settings' && !C.devices && !C.devErr && !C.devBusy && S.session && S.session.paired) loadDevices(); if (C.at === 'settings' && S.view !== 'settings') { C.devices = null; C.devErr = ''; C.open = null; } C.at = S.view; });
App.settingsOpen = id => { C.open = id; };                         // from another page, before App.go('settings')

const PART = { remote: 'phone', backup: 'backup' };
App.on('set.open', id => { const was = C.open; C.open = id || null; App.select(PART[id] || null); const p = App.$('#page'); if (p) p.scrollTop = 0; setTimeout(() => { const el = document.getElementById(id ? 'set-h' : 'set-r-' + was); if (el) el.focus({ preventScroll: !!id }); }, 30); });
App.on('set.qr', id => { C.qr = id; App.render(); });
App.on('set.lang', l => { if (l !== S.lang) App.actions.lang(); });
App.on('set.start', a => App.start(a, {}));
App.on('set.problem', part => { App.go('home'); App.select(part); });
App.on('set.devices', loadDevices);
App.on('set.revoke', id => {
  const d = (C.devices || []).find(x => String(x.id) === id); if (!d) return;
  App.dialog({ title: t(`Gỡ ${d.name}?`, `Remove ${d.name}?`), body: `<p>${t('Thiết bị này sẽ không vào được trang điều khiển nữa. Ứng dụng Immich và ảnh trên đó không bị ảnh hưởng.', 'It will lose access to this control panel. The Immich app and photos on that device aren\'t affected.')}</p>${S.session && S.session.pin_set === false ? '' : `<label class="field" for="set-rm-pin"><span>${t('Mã PIN 6 số', '6-digit PIN')}</span><input id="set-rm-pin" class="pin" type="password" inputmode="numeric" autocomplete="off" maxlength="6"></label>`}`, actions: [{ label: t('Gỡ thiết bị', 'Remove device'), a: 'set.revoke-yes:' + id, id: 'set-yes' }] });
});
App.on('set.revoke-yes', async id => {
  const f = document.getElementById('set-rm-pin'), pin = f ? f.value : '';
  if (f && !/^\d{6}$/.test(pin)) { App.toast(t('Mã PIN gồm đúng 6 số.', 'The PIN must be 6 digits.')); return f.focus(); }
  App.closeDialog(); C.revoking = id; App.render();
  try {
    await App.data.revoke(id, pin); await loadDevices();
    // The list is read again: the device counts as removed only when it is really gone from it.
    if (C.devices && !C.devices.some(x => String(x.id) === id)) App.toast(t('Đã gỡ thiết bị.', 'Device removed.'));
    else if (C.devices && !App.data.demo) App.toast(t('Thiết bị vẫn còn trong danh sách. Thử lại.', 'The device is still listed. Try again.'));
  } catch (e) { App.toast(K.err(e)); }
  C.revoking = ''; App.render();
});
App.on('set.logout', () => App.dialog({ title: t('Đăng xuất khỏi thiết bị này?', 'Sign out of this device?'), body: `<p>${t('Muốn vào lại, bạn phải lấy mã ghép mới trên máy chủ.', 'To sign back in, you\'ll need a new pairing code from the server.')}</p>`, actions: [{ label: t('Đăng xuất', 'Sign out'), a: 'set.logout-yes', id: 'set-yes' }] }));
App.on('set.logout-yes', async () => { App.closeDialog(); try { await App.data.logout(); C.devices = null; App.go('home'); } catch (e) { App.toast(K.err(e)); } });
})();

/* Activity log: what was done, when, from which device, and whether the machine was measured again afterwards. */
(() => {
  'use strict';
  const App = window.App, t = App.t, esc = App.esc;
  const L = { items: null, error: null, busy: false, show: 'all', device: '' };

  // Only "succeeded" means that the result was measured. Every other state says so in words, not by colour alone.
  const STATE = {
    succeeded: ['ok', 'check', () => t('Đã xác minh', 'Done and verified')],
    verify_failed: ['warn', 'alert', () => t('Đã làm, chưa đạt khi đo lại', 'Done, but the problem is still there')],
    failed: ['bad', 'alert', () => t('Không xong', 'Failed')],
    interrupted: ['warn', 'alert', () => t('Bị ngắt giữa chừng', 'Interrupted')],
    needs_reboot: ['warn', 'refresh', () => t('Chờ khởi động lại máy', 'Restart needed')],
    running: ['run', 'refresh', () => t('Đang chạy', 'Running')],
    unknown: ['none', 'wait', () => t('Không rõ kết quả', 'Result unknown')]
  };
  // The server keeps "ok" for events that change nothing on the machine, such as pairing a device.
  const stateOf = s => s === 'ok' ? 'succeeded' : STATE[s] ? s : 'unknown';
  const good = i => stateOf(i.state) === 'succeeded', running = i => stateOf(i.state) === 'running';

  async function load() {
    if (L.busy) return; L.busy = true; L.error = null;
    try { const r = await App.data.activity(); L.items = (Array.isArray(r) ? r : (r && r.items) || []).slice().sort((a, b) => b.at - a.at); }
    catch (e) { L.error = App.kit.err(e); }
    L.busy = false; if (App.s.view === 'log') App.render();
  }

  const FILTERS = () => [['all', t('Tất cả', 'All'), () => true], ['todo', t('Cần xem lại', 'Problems'), i => !good(i) && !running(i)], ['ok', t('Đã xác minh', 'Verified'), good]];

  function filters(items) {
    const devs = [...new Set(items.map(i => i.device).filter(Boolean))];
    return `<div class="lg-bar"><div class="lg-seg" role="group" aria-label="${t('Lọc theo kết quả', 'Filter by result')}">${FILTERS().map(([id, name, f]) =>
      `<button type="button" id="lg-f-${id}" data-a="log.show:${id}" aria-pressed="${L.show === id}">${name} <span class="lg-n">${App.num(items.filter(f).length)}</span></button>`).join('')}</div>
      ${devs.length > 1 ? `<label class="lg-dev"><span>${t('Thiết bị', 'Device')}</span><select id="lg-dev"><option value="">${t('Mọi thiết bị', 'Any device')}</option>${devs.map(d => `<option value="${esc(d)}" ${d === L.device ? 'selected' : ''}>${esc(d)}</option>`).join('')}</select></label>` : ''}</div>`;
  }

  const row = i => {
    const st = STATE[stateOf(i.state)];
    return `<li class="lg-row is-${st[0]}"><span class="lg-ic">${App.ic(st[1], 20)}</span>
      <time class="lg-at" datetime="${new Date(i.at * 1000).toISOString()}">${App.clock(i.at)}</time>
      <div class="lg-what"><strong>${esc(App.T(i.title))}</strong><span class="lg-by">${i.device ? t('Từ ', '') + esc(i.device) : t('Máy tự chạy', 'Automatic')}</span></div>
      <span class="lg-st">${st[2]()}</span></li>`;
  };

  function list(all) {
    const f = FILTERS().find(x => x[0] === L.show)[2], items = all.filter(i => f(i) && (!L.device || i.device === L.device));
    if (!items.length) return `<div class="x-empty"><h2>${t('Không có việc nào khớp bộ lọc', 'Nothing matches this filter')}</h2><p>${t(`Nhật ký vẫn còn ${App.num(all.length)} việc khác.`, `The full list has ${all.length === 1 ? '1 entry' : App.num(all.length) + ' entries'}.`)}</p><button type="button" class="btn" data-a="log.reset">${t('Bỏ lọc', 'Clear the filter')}</button></div>`;
    const days = []; for (const i of items) { const d = App.date(i.at); if (!days.length || days[days.length - 1][0] !== d) days.push([d, []]); days[days.length - 1][1].push(i); }
    return days.map(([d, xs]) => `<section class="lg-day"><h2>${d}</h2><ol>${xs.map(row).join('')}</ol></section>`).join('');
  }

  App.view('log', {
    title: () => t('Nhật ký', 'Activity'), wide: true,
    render() {
      let body;
      if (L.error) body = `<div class="x-empty" role="alert"><h2>${t('Chưa đọc được nhật ký', 'Couldn\'t load the activity log')}</h2><p>${esc(L.error)}</p><p>${t('Các việc đã làm vẫn được ghi trên máy chủ.', 'Everything is still recorded on the server.')}</p><button type="button" class="btn" data-a="log.load">${t('Đọc lại', 'Try again')}</button></div>`;
      else if (!L.items) body = `<div class="x-wait" role="status">${t('Đang đọc nhật ký', 'Loading')}</div>`;
      else if (!L.items.length) body = `<div class="x-empty"><h2>${t('Chưa có việc nào', 'Nothing here yet')}</h2><p>${t('Trang này chưa làm thay đổi gì trên máy. Khi bạn sửa lỗi, sao lưu hay cập nhật, từng việc sẽ hiện ở đây.', 'Repairs, backups and updates will show up here.')}</p></div>`;
      else body = filters(L.items) + list(L.items);
      return `<div class="x-page"><p class="dim">${t('Việc gì, lúc nào, từ thiết bị nào, và máy đã đo lại chưa.', 'What was done, when, and from which device.')}</p>${body}
        ${App.s.tech ? `<p class="x-note">${t('Nhật ký đầy đủ của công cụ nằm trên máy chủ:', 'The full log of the tool is on the server:')} <code>/var/log/izz-immich.log</code></p>` : ''}</div>`;
    },
    mounted(el) {
      if (!L.items && !L.error) load();
      const s = el.querySelector('#lg-dev'); if (s) s.addEventListener('change', () => { L.device = s.value; App.render(); });
    }
  });
  App.on('log.show', id => { L.show = id; App.render(); });
  App.on('log.reset', () => { L.show = 'all'; L.device = ''; App.render(); });
  App.on('log.load', () => { L.error = null; L.items = null; App.render(); });
  // The list is read again on every visit and when a job ends, so that it never shows less than what was done.
  let seen = '';
  App.onRender(() => { const j = App.s.job && App.s.job.job, k = App.s.view + (j ? j.id + j.state : ''); if (k === seen) return; seen = k; if (App.s.view === 'log' && L.items) load(); });
})();

/* Connection lost, or measurements that are too old. Whatever a view says, this notice stands above it: old numbers never pass for the present state. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, esc = App.esc, K = App.kit;
const R = { wait: 3, left: 3, busy: false, help: false, was: false };
const MAX = 20;                                                   // seconds between two tries, at most

const kind = () => S.session && S.session.paired === false && !S.offline ? '' : S.offline ? 'offline' : S.status && S.stale ? 'stale' : '';
App.kit.lost = kind;
const measured = () => S.status && S.status.measured_at;
const rebooting = () => { const j = S.job && S.job.job; return !!(j && j.state === 'needs_reboot'); };

function how() {
  const steps = K.here() ? [
    [t('Xem máy chủ có đang bật không', 'Make sure the server is on'), t('Đèn nguồn sáng, dây mạng còn cắm.', 'The power light should be on and the network cable plugged in.')],
    [t('Mở lại cửa sổ nối trên máy tính này', 'Reconnect from this computer'), t('Dán lại đúng khối lệnh bạn đã dùng lần đầu vào PowerShell hoặc Terminal. Nếu bạn tự nối bằng tay, thay phần viết hoa rồi chạy:', 'Paste the same commands you used the first time into PowerShell or Terminal. If you connect manually, replace the part in capitals and run:'), K.cmd('ssh -N -L 8686:127.0.0.1:8686 -L 2283:127.0.0.1:2283 TEN@DIA-CHI-MAY-CHU'.replace('TEN@DIA-CHI-MAY-CHU', t('TEN@DIA-CHI-MAY-CHU', 'USER@SERVER-ADDRESS')))],
    [t('Để yên trang này', 'Leave this page open'), t('Nối được là trang tự cập nhật, không cần tải lại.', 'It updates by itself once you\'re connected.')],
  ] : [
    [t('Bật Tailscale trên thiết bị này', 'Turn on Tailscale on this device'), t('Mở ứng dụng Tailscale, kiểm tra đang nối và đúng tài khoản.', 'Open the Tailscale app and make sure it\'s connected with the right account.')],
    [t('Xem máy chủ có đang bật không', 'Make sure the server is on'), t('Đèn nguồn sáng, dây mạng còn cắm.', 'The power light should be on and the network cable plugged in.')],
    [t('Để yên trang này', 'Leave this page open'), t('Nối được là trang tự cập nhật, không cần tải lại.', 'It updates by itself once you\'re connected.')],
  ];
  return `<ol class="su-how">${steps.map(([a, b, c]) => `<li><strong>${a}</strong><span>${b}</span>${c || ''}</li>`).join('')}</ol>`;
}
const when = () => measured() ? t(`Số đo cuối lúc ${App.clock(measured())} ${App.date(measured())}`, `Last checked at ${App.clock(measured())} ${App.date(measured())}`) + ', <span data-of="ago"></span>.' : t('Chưa có số đo nào.', 'Nothing has been checked yet.');

App.offlineHTML = () => {
  const k = kind(); if (!k) return '';
  if (k === 'stale') return `<section class="of" aria-labelledby="of-h"><h2 id="of-h">${App.ic('alert', 24)}${t('Không rõ tình trạng', 'Status unknown')}</h2><p>${t('Máy chủ còn trả lời, nhưng số đo đã cũ. Các con số bên dưới có thể không còn đúng.', 'The server is responding, but its last check is old. The numbers below may be out of date.')}</p><p class="dim">${when()}</p><div class="acts"><button type="button" class="btn" id="of-now" data-a="of.now">${t('Đo lại', 'Check again')}</button></div>
    <details class="su-more"><summary>${t('Vẫn không có số đo mới?', 'Still not updating?')}</summary><p>${t('Chạy lệnh này trên máy chủ để khởi động lại phần đo. Immich không bị ảnh hưởng.', 'Run this on the server to restart the health check. Immich isn\'t affected.')}</p>${K.cmd('sudo systemctl restart izz-immich-collector.service')}</details></section>`;
  const boot = rebooting();
  return `<section class="of" aria-labelledby="of-h"><h2 id="of-h">${App.ic('alert', 24)}${boot ? t('Đang chờ máy khởi động lại', 'Waiting for the server to restart') : t('Mất kết nối, không rõ tình trạng', 'Connection lost, status unknown')}</h2>
    <p>${boot ? t('Thường mất 1 đến 3 phút.', 'This usually takes 1 to 3 minutes.') : App.busy() ? t('Việc đang làm chạy riêng trên máy chủ, không dừng vì trang này mất kết nối.', 'The job runs on the server and doesn\'t stop when the connection drops.') : t('Mất kết nối chưa có nghĩa là máy hỏng. Thường là đường nối từ thiết bị này bị ngắt.', 'This doesn\'t mean the server is broken. Usually it\'s just the connection from this device.')}</p>
    <p class="dim">${when()}</p>
    <div class="acts of-acts"><button type="button" class="btn" id="of-now" data-a="of.now">${t('Thử nối lại', 'Try again')}</button><span class="dim small" data-of="next"></span></div>
    <h3>${t('Nếu mãi chưa nối được', 'If it doesn\'t come back')}</h3>${how()}</section>`;
};

/* Words that change every second are written straight into their element, so the page is not redrawn and focus stays where it is. */
const put = (sel, text) => { for (const el of document.querySelectorAll(sel)) if (el.textContent !== text) el.textContent = text; };
const age = () => S.offline && S.age == null && measured() ? Date.now() / 1000 - measured() : S.age;
function words() {
  const a = age(); put('[data-of="ago"]', a == null ? t('không rõ bao lâu', 'time unknown') : App.ago(a < 60 ? a : Math.floor(a / 60) * 60));
  put('[data-of="next"]', R.busy ? t('Đang thử nối', 'Trying now') : t(`Tự thử lại sau ${R.left} giây`, `Next try in ${R.left} s`));
}
App.onRender(() => {
  const k = kind(); document.documentElement.dataset.lost = k;
  if (k && !R.was) { R.wait = R.left = 3; App.say(k === 'offline' ? t('Mất kết nối. Không rõ tình trạng máy chủ.', 'Connection lost. Server status unknown.') : t('Số đo đã cũ. Không rõ tình trạng máy chủ.', 'The last check is old. Server status unknown.')); }
  if (!k && R.was) App.toast(R.was === 'offline' ? t('Đã nối lại với máy chủ.', 'Reconnected to the server.') : t('Đã có số đo mới.', 'Up to date again.'));
  R.was = k; if (k) words();
});
async function attempt(asked) {
  if (R.busy) return; R.busy = true; words();
  try { await App.data.refresh(); } catch { /* still away: the notice already says so, and the next try is scheduled */ }
  R.busy = false; R.wait = asked ? 3 : Math.min(MAX, Math.round(R.wait * 1.6)); R.left = R.wait; words(); App.render();
  if (asked && kind()) App.toast(kind() === 'offline' ? t('Vẫn chưa nối được.', 'Still not connected.') : t('Chưa có số đo mới.', 'No new check yet.'));
}
setInterval(() => { if (kind() !== 'offline' || R.busy || document.hidden) return; if (--R.left <= 0) attempt(false); else words(); }, 1000);
addEventListener('online', () => { if (S.offline) attempt(false); });
document.addEventListener('visibilitychange', () => { if (!document.hidden && S.offline) attempt(false); });
App.on('of.now', () => attempt(true));

/* The overview has no old content worth keeping: it asks for this panel instead of its own.
   The server may also be reachable while Docker or Immich could not be measured; then the detectors say what is missing. */
App.panelOffline = () => App.offlineHTML() || (App.issues().length && App.panelIssues ? App.panelIssues() : `<section class="of"><h2>${App.ic('alert', 24)}${t('Không rõ tình trạng', 'Status unknown')}</h2><p>${t('Máy chủ trả lời nhưng chưa đo được Docker hoặc Immich, nên trang không kết luận.', 'The server is responding, but Docker or Immich couldn\'t be checked.')}</p><div class="acts"><button type="button" class="btn" id="of-now" data-a="of.now">${t('Đo lại', 'Check again')}</button></div></section>`);
/* This file is loaded after every view, so no page can forget the notice. Pairing without a device has no measurement to doubt. */
for (const [name, v] of Object.entries(App.views)) { if (name === 'home') continue; const own = v.render; v.render = () => { const h = App.offlineHTML(); return h ? h + `<div class="of-old" data-view="${esc(name)}">${own()}</div>` : own(); }; }
/* Views may bring their own words for the stage. When the state is unknown, the overview line of 11-overview.js speaks instead. */
const head = App.regions.head;
App.region('head', () => { const v = App.views[K.shown()]; if (!v || !v.head || (kind() && K.shown() !== 'pair')) return head ? head() : `<h1>${App.unknown() ? t('Không rõ tình trạng', 'Status unknown') : ''}</h1>`; const [a, b] = v.head(); return `<div class="topbar">${App.backHTML()}${App.langHTML()}</div><div class="su-head"><h1>${esc(a)}</h1>${b ? `<p>${esc(b)}</p>` : ''}</div>`; });
})();
