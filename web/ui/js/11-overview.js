/* The shell around every page (rail, status sentence, quick controls, instruments) and the overview page. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic, Scene = App.scene;

/* ---------- facts used in several places ---------- */
const paired = () => !(S.session && S.session.paired === false);
const installed = () => !!S.status && S.status.installed !== false;
/* The overview hands its panel to the pairing or the installation page while one of them is due.
   A page may say that it is not finished yet (holds), so that the end of the installation stays on screen. */
const guest = () => { const v = App.views; return !paired() ? 'pair' : (S.status && S.status.installed === false) || (v.setup && v.setup.holds && v.setup.holds()) ? 'setup' : null; };
const guestView = () => App.views[guest()] || null;
const open = sev => App.issues().filter(i => i.severity === sev);
const stuck = i => (i.blocked_by || []).some(c => App.issue(c));
/* The one fix to offer: the first problem that has an action and does not wait for another one. */
const nextFix = () => App.issues().find(i => i.severity !== 'info' && i.action && !i.security && !stuck(i)) || null;
const patches = () => ((S.status && S.status.updates) || []).filter(u => u.security && u.available);
const UP = { immich: 'Immich', ubuntu: 'Ubuntu', docker: 'Docker', tailscale: 'Tailscale', tool: 'izz-immich' };
const link = id => { const l = ((S.status && S.status.links) || []).find(x => x.id === id); return l && /^https?:\/\//i.test(l.url) ? l.url : null; };
const n0 = x => App.num(x);
const has = x => x != null && Number.isFinite(+x);

/* ---------- rail ---------- */
App.region('rail', () => {
  if (!paired()) return `<div class="brand"><b>izz-immich</b></div>`;
  const host = S.status && S.status.host && S.status.host.name, mark = (on, word) => on ? `<i class="mk"></i><span class="sr">, ${word}</span>` : '';
  const items = [['home', 'home', t('Tổng quan', 'Overview'), ''],
    ['backup', 'backup', t('Sao lưu', 'Backup'), mark(!App.unknown() && App.issueOfPart('backup'), t('có việc nên xem', 'needs a look'))],
    ['update', 'update', t('Cập nhật', 'Updates'), mark(!App.unknown() && patches().length, t('có bản vá bảo mật', 'security fix waiting'))],
    ['settings', 'settings', t('Thiết lập', 'Settings'), ''], ['log', 'log', t('Nhật ký', 'Activity'), '']];
  return `<div class="brand"><b>izz-immich</b>${host ? `<span>${esc(host)}</span>` : ''}</div>
<ul class="nav">${items.map(([v, i, name, m]) => `<li><a id="nav-${v}" href="#${v}" data-a="go:${v}" ${S.view === v ? 'aria-current="page"' : ''}>${ic(i, 22)}<span>${name}</span>${m}</a></li>`).join('')}</ul>
<div class="opts"><button type="button" id="opt-tech" role="switch" aria-checked="${S.tech}" data-a="tech"><span>${t('Chi tiết kỹ thuật', 'Technical details')}</span><i class="sw"></i></button>
<button type="button" id="opt-lang" data-a="lang" lang="${S.lang === 'vi' ? 'en' : 'vi'}">${S.lang === 'vi' ? 'English' : 'Tiếng Việt'}</button></div>`;
});

/* ---------- the status sentence ---------- */
function sentence() {
  if (!paired()) return [t('Trình duyệt này chưa ghép với máy', 'This browser is not paired yet'), t('Ghép một lần, sau đó mở là xem được ngay.', 'Pair it once. After that it opens right away.')];
  if (!S.status && !S.offline) return [t('Đang đo máy', 'Measuring the server'), ''];
  if (App.unknown()) {
    const at = S.status && S.status.measured_at;
    return [t('Không rõ tình trạng', 'Status unknown'), S.offline ? t('Trang này đang mất kết nối với máy chủ.', 'This page has lost the server.') + (at ? ' ' + t(`Số đo cuối lúc ${App.clock(at)}, ${App.date(at)}.`, `Last measured at ${App.clock(at)}, ${App.date(at)}.`) : '')
      : S.stale ? t(`Số đo đã cũ, lần cuối lúc ${App.clock(at)}, ${App.date(at)}.`, `The measurement is old, last taken at ${App.clock(at)}, ${App.date(at)}.`)
      : t('Kết nối được, nhưng máy chưa đo được Docker hoặc Immich.', 'Connected, but Docker or Immich could not be measured.')];
  }
  if (!installed()) return [t('Máy chưa cài Immich', 'Immich is not installed yet'), t('Trả lời vài câu hỏi, phần còn lại máy tự làm.', 'Answer a few questions. The server does the rest.')];
  if (App.busy()) {
    const s = S.job.steps, i = s.findIndex(x => x.state === 'run');
    return [T(S.job.job.title), i < 0 ? '' : t(`Bước ${i + 1} trên ${s.length}: ${T(s[i].title)}`, `Step ${i + 1} of ${s.length}: ${T(s[i].title)}`)];
  }
  const bad = open('critical'), warn = open('warning'), im = S.status.immich || {}, bk = S.status.backup || {};
  if (bad.length === 1) return [T(bad[0].title), T(bad[0].summary)];
  if (bad.length) { const n = bad.length + warn.length, root = bad.find(i => !stuck(i)) || bad[0]; return [t(`Có ${n} việc cần sửa`, `${n} things to fix`), t('Bắt đầu từ: ', 'Start with: ') + T(root.title)]; }
  if (warn.length === 1) return [T(warn[0].title), T(warn[0].summary)];
  if (warn.length) return [t(`Có ${warn.length} việc nên xem`, `${warn.length} things worth a look`), T(warn[0].title)];
  if (S.status.overall !== 'ok') return [t('Có điều cần xem lại', 'Something needs a look'), t('Máy báo chưa ổn nhưng chưa nêu được lý do.', 'The server reports a problem without naming it.')];
  const facts = [];
  if (has(im.assets)) facts.push(t(`${n0(im.assets)} ảnh và video.`, `${n0(im.assets)} photos and videos.`));
  if (bk.last_ok_at) facts.push(t(`Sao lưu gần nhất ${App.date(bk.last_ok_at)} lúc ${App.clock(bk.last_ok_at)}.`, `Last backup ${App.date(bk.last_ok_at)} at ${App.clock(bk.last_ok_at)}.`));
  return [t('Máy đang ổn', 'All is well'), facts.join(' ')];
}
function security() {
  if (!paired() || !installed() || App.unknown() || App.busy() || S.view === 'update') return '';
  const p = patches(), i = App.issues().find(x => x.security); if (!p.length && !i) return '';
  const what = p.map(u => `${UP[u.id] || u.id} ${u.available}`).join(', ') || T(i.title);
  return `<button type="button" id="sec" class="sec ${i && i.severity === 'critical' ? 'hot' : ''}" data-a="go:update">${ic('shield', 22)}<span><b>${t('Cài bản vá bảo mật', 'Install the security fix')}</b> <span>${esc(what)}</span></span>${ic('right', 18)}</button>`;
}
App.region('head', () => {
  const sel = Scene.parts.includes(S.sel) && paired() && installed() && !App.busy() ? S.sel : null;
  if (sel) {
    const st = Scene.state(sel), fact = Scene.fact(sel);
    return `${S.view === 'home' ? `<button type="button" id="back" class="back" data-a="whole">${ic('left', 18)}${t('Toàn cảnh', 'Whole machine')}</button>` : ''}
<h1>${esc(Scene.name(sel))}</h1><p class="sub st-${st}">${esc([fact, Scene.word(st)].filter(Boolean).join(', '))}</p>`;
  }
  const [h, sub] = sentence();
  return `<h1 class="${h.length > 20 ? 'long' : ''}">${esc(h)}</h1><p class="sub">${esc(sub)} <span class="age"></span></p>${security()}`;
});
/* The age changes every second, so it stays out of the region html: only this text node is touched. */
App.onRender(() => {
  const e = document.querySelector('#head .age'); if (!e) return;
  const v = App.unknown() || !paired() || S.age == null || App.busy() || !installed() ? '' : S.age < 60 ? t('Vừa đo.', 'Just measured.') : t('Đo ', 'Measured ') + App.ago(S.age) + '.';
  if (e.textContent !== v) e.textContent = v;
});

/* ---------- round controls ---------- */
App.region('controls', () => {
  if (S.view !== 'home' || guest() || (!S.status && !S.offline)) return '';
  const c = [], add = (id, icon, label, a, cls = '') => c.push(`<li><button type="button" id="qc-${id}" class="qc ${cls}" data-a="${esc(a)}"><i>${ic(icon, 24)}</i><span>${esc(label)}</span></button></li>`);
  const lost = App.unknown(), fix = nextFix(), im = Scene.state('immich'), url = link('immich');
  if (!lost && App.busy()) add('job', 'wait', t('Xem tiến trình', 'See progress'), 'to-page');
  else if (!lost && fix) add('fix', 'bolt', T(fix.action.label), 'fix:' + fix.code, fix.severity === 'critical' ? 'hot' : 'warm');
  if (!lost && url && im !== 'bad') c.push(`<li><a id="qc-open" class="qc" href="${esc(url)}" target="_blank" rel="noopener noreferrer"><i>${ic('open', 24)}</i><span>${t('Mở Immich', 'Open Immich')}</span></a></li>`);
  if (!lost && !App.busy()) {
    const b = S.status.backup || {};
    if (!b.enabled) { if (!fix || fix.part !== 'backup') add('bk', 'backup', t('Bật sao lưu', 'Turn on backup'), 'go:backup'); }
    else if (!App.issueOfPart('backup')) add('bk', 'backup', t('Sao lưu ngay', 'Back up now'), 'start:backup.run');
  }
  add('again', 'refresh', t('Kiểm tra lại', 'Check again'), 'refresh');
  return `<ul>${c.join('')}</ul>`;
});
const start = (action, args) => App.start ? App.start(action, args || {}) : App.toast(t('Phần chạy việc chưa có trong bản này.', 'This build cannot run actions.'));
App.on('start', a => start(a));
App.on('fix', code => { const i = App.issue(code); if (i && i.action) start(i.action.id, i.action.args); });
App.on('to-page', () => { const p = App.$('#page'); p.scrollIntoView({ block: 'start' }); p.focus({ preventScroll: true }); });

/* ---------- instruments ---------- */
const none = () => t('chưa đo được', 'not measured');
/* A straight scale from 0 to max. The needle is left out when there is no value: a needle at zero would be a lie. */
const scale = (val, max, extra = '') => `<div class="scale" aria-hidden="true">${[0, 25, 50, 75, 100].map(x => `<i class="tick" data-x="${x}"></i>`).join('')}${extra}${has(val) && max > 0 ? `<i class="fill" data-w="${pct(val, max)}"></i><i class="needle" data-x="${pct(val, max)}"></i>` : ''}</div>`;
const pct = (v, max) => Math.max(0, Math.min(100, v / max * 100)).toFixed(2);
const small = (cls, name, val, unit, max, ends) => `<div class="ins ${cls}"><h2>${name}</h2><p class="val">${val == null ? `<span class="no">${none()}</span>` : `<b>${val}</b><span>${unit}</span>`}</p>${scale(val == null ? null : max[0], max[1])}<p class="ends" aria-hidden="true"><span>${ends[0]}</span><span>${ends[1]}</span></p></div>`;

let night = null, hover = null;                       // the night being read: by keyboard, by pointer
const nights = () => (S.history && S.history.nights) || [];
const NIGHT = { ok: ['sao lưu đạt', 'backup good'], partial: ['sao lưu thiếu một phần', 'backup incomplete'], failed: ['sao lưu hỏng', 'backup failed'], none: ['không có bản sao lưu', 'no backup'] };
const day = s => { const m = /^(\d{4})-(\d\d)-(\d\d)$/.exec(s); return m ? (S.lang === 'en' ? new Date(+m[1], m[2] - 1, +m[3]).toLocaleDateString('en-GB', { day: 'numeric', month: 'short' }) : `${+m[3]}/${+m[2]}`) : String(s); };
const nightText = n => t(`Đêm ${day(n.date)}, `, `Night of ${day(n.date)}, `) + t(...(NIGHT[n.state] || ['không rõ', 'unknown']));

App.region('strip', () => {
  if (guest() || !S.status) return '';
  const m = S.status.metrics || {}, free = m.disk_free_gb, total = m.disk_total_gb, ns = nights(), ok = ns.filter(n => n.state === 'ok').length, bk = S.status.backup || {};
  const low = !has(free) ? '' : free < 5 ? 'st-bad' : free < 20 ? 'st-warn' : '', cur = night == null ? ns.length - 1 : Math.min(night, ns.length - 1);
  const need = has(total) && total > 20 ? `<i class="need" data-x="${pct(20, total)}"></i>` : '';
  return `<h2 class="sr">${t('Số đo', 'Measurements')}</h2>
<div class="ins i-disk ${low}"><h2>${t('Còn trống trên ổ chính', 'Free on the main disk')}</h2><p class="val">${has(free) ? `<b>${esc(App.gb(+free))}</b><span>${has(total) ? t('trên ', 'of ') + esc(App.gb(+total)) : ''}</span>` : `<span class="no">${none()}</span>`}</p>
${scale(has(free) ? free : null, has(total) ? total : 0, need)}<p class="ends"><span aria-hidden="true">0</span>${need ? `<span class="need-t" data-x="${pct(20, total)}">${t('cần 20 GB', 'needs 20 GB')}</span>` : ''}<span aria-hidden="true">${has(total) ? esc(App.gb(+total)) : ''}</span></p></div>
<div class="ins i-nights"><h2>${t('Sao lưu 30 đêm qua', 'Backups, last 30 nights')}</h2>${!ns.length ? `<p class="val"><span class="no">${bk.enabled ? t('chưa có đêm nào', 'no night yet') : t('chưa bật', 'off')}</span></p>` : `<p class="val nights-read" data-sum="${esc(t(`${ok}|trên ${ns.length} đêm đạt`, `${ok}|of ${ns.length} nights good`))}"></p>
<div id="nights" class="nights" tabindex="0" role="slider" aria-label="${t('Đọc từng đêm', 'Read each night')}" aria-valuemin="1" aria-valuemax="${ns.length}" aria-valuenow="${cur + 1}" aria-valuetext="${esc(nightText(ns[cur]))}">${ns.map(n => `<i data-s="${esc(NIGHT[n.state] ? n.state : 'none')}"></i>`).join('')}</div>
<p class="ends" aria-hidden="true"><span>${esc(day(ns[0].date))}</span><span>${esc(day(ns[ns.length - 1].date))}</span></p>`}</div>
${small('i-cpu', 'CPU', has(m.cpu_pct) ? n0(m.cpu_pct) : null, '%', [m.cpu_pct, 100], ['0', '100'])}
${small('i-ram', 'RAM', has(m.ram_used_gb) ? App.num(m.ram_used_gb, 1) : null, 'GB', [m.ram_used_gb, m.ram_total_gb], ['0', has(m.ram_total_gb) ? n0(m.ram_total_gb) : ''])}
${small('i-temp', t('Nhiệt độ', 'Temperature'), has(m.temp_c) ? n0(m.temp_c) : null, '°C', [m.temp_c, 100], ['0', '100'])}`;
});

/* Reading one night: the sentence above the bars changes, the bars stay as they are. */
function readNight() {
  const box = App.$('#nights'), out = document.querySelector('#strip .nights-read'); if (!box || !out) return;
  const ns = nights(), i = hover != null ? hover : night != null && document.activeElement === box ? night : null, n = i == null ? null : ns[Math.min(i, ns.length - 1)];
  const [a, b] = out.dataset.sum.split('|'), html = n ? `<span class="one n-${NIGHT[n.state] ? n.state : 'none'}">${esc(nightText(n))}</span>` : `<b>${esc(a)}</b><span>${esc(b)}</span>`;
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
  if (!a.length) return `<p class="dim">${t('Chưa có việc nào được ghi lại.', 'Nothing has been recorded yet.')}</p>`;
  return `<ul class="rowlist acty">${a.slice(0, max).map(x => { const d = DONE[x.state] || ['wait', '', ['không rõ kết quả', 'result unknown']]; return `<li><span class="${d[1]}">${ic(d[0], 20)}</span><div><b>${esc(T(x.title))}</b><span>${t(...d[2])}, ${esc(App.date(x.at))} ${esc(App.clock(x.at))}</span></div></li>`; }).join('')}</ul>`;
}
const LINKS = { immich: ['immich', ['Immich', 'Immich'], ['Xem ảnh', 'See the photos']], tailscale: ['net', ['Tailscale', 'Tailscale'], ['Truy cập từ xa', 'Remote access']],
  beszel: ['system', ['Beszel', 'Beszel'], ['Biểu đồ theo dõi máy', 'Server charts']], dockhand: ['settings', ['Dockhand', 'Dockhand'], ['Quản lý container', 'Container manager']] };
const shortcuts = () => { const l = Object.keys(LINKS).filter(link); return l.length ? `<section><h3>${t('Mở nhanh', 'Shortcuts')}</h3><ul class="rowlist short">${l.map(id => `<li><a href="${esc(link(id))}" target="_blank" rel="noopener noreferrer">${ic(LINKS[id][0], 22)}<span><b>${t(...LINKS[id][1])}</b><span>${t(...LINKS[id][2])}</span></span>${ic('open', 18)}<span class="sr">${t('mở trong thẻ mới', 'opens in a new tab')}</span></a></li>`).join('')}</ul></section>` : ''; };
/* Something could not be measured, or is only worth knowing. Said here in full, because the issue list may be hidden. */
const notes = part => { const n = open('info').filter(i => !part || i.part === part); return n.length ? `<section><h3>${t('Chưa rõ', 'Not certain')}</h3><ul class="rowlist notes">${n.map(i => `<li><b>${esc(T(i.title))}</b>${i.summary ? `<span>${esc(T(i.summary))}</span>` : ''}${i.guide ? `<span>${esc(T(i.guide.text))}</span>` : ''}</li>`).join('')}</ul></section>` : ''; };

const kv = rows => `<dl class="kv">${rows.filter(Boolean).map(([k, v]) => `<div><dt>${k}</dt><dd>${v === '' || v == null ? none() : esc(v)}</dd></div>`).join('')}</dl>`;
const when = e => e ? `${App.clock(e)}, ${App.date(e)}` : '';
/* Free space over the last days, with the 20 GB line. Plain numbers follow in words for those who cannot see it. */
function diskChart() {
  const d = ((S.history && S.history.disk) || []).filter(p => has(p[1])); if (d.length < 2) return '';
  const max = Math.max(40, ...d.map(p => +p[1])) * 1.1, t0 = d[0][0], span = d[d.length - 1][0] - t0 || 1, X = p => ((p[0] - t0) / span * 336).toFixed(1), Y = v => (120 - v / max * 120).toFixed(1), last = d[d.length - 1];
  return `<figure class="dchart"><figcaption>${t(`Dung lượng trống, ${d.length} ngày`, `Free space, ${d.length} days`)}</figcaption><svg viewBox="0 0 336 121" role="img" aria-label="${esc(t(`Từ ${App.gb(+d[0][1])} đến ${App.gb(+last[1])}. Thấp nhất ${App.gb(Math.min(...d.map(p => +p[1])))}.`, `From ${App.gb(+d[0][1])} to ${App.gb(+last[1])}. Lowest ${App.gb(Math.min(...d.map(p => +p[1])))}.`))}"><path class="lim" d="M0 ${Y(20)}H336"/><path class="cur" d="M${d.map(p => X(p) + ' ' + Y(+p[1])).join('L')}"/><circle cx="336" cy="${Y(+last[1])}" r="3.5"/></svg>
<p class="ends"><span>${esc(App.date(d[0][0]))}: ${esc(App.gb(+d[0][1]))}</span><span>${t('vạch ngang: 20 GB', 'line: 20 GB')}</span><span>${esc(App.gb(+last[1]))}</span></p></figure>`;
}
const PART = {
  phone: s => `<p class="dim">${t('Ứng dụng Immich trên điện thoại gửi ảnh mới về máy này.', 'The Immich app on the phone sends new photos to this server.')}</p>${kv([[t('Điện thoại', 'Phones'), T(App.part('phone').fact)], [t('Địa chỉ nhập vào ứng dụng', 'Address for the app'), link('immich') || '']])}`,
  net: s => `<p class="dim">${t('Tailscale là đường riêng giữa điện thoại và máy. Không mở cổng nào ra Internet.', 'Tailscale is a private line between phone and server. No port is opened to the internet.')}</p>${kv([[t('Tình trạng', 'State'), T(App.part('net').fact)]])}<div class="acts"><button type="button" class="btn line" data-a="go:settings">${t('Thiết lập truy cập từ xa', 'Remote access settings')}</button></div>`,
  immich: s => { const i = s.immich || {}; return kv([[t('Phiên bản', 'Version'), i.version], [t('Ảnh và video', 'Photos and videos'), has(i.assets) ? n0(i.assets) : ''], [t('Dịch vụ đang chạy', 'Services running'), has(i.running) && has(i.required) ? t(`${i.running} trên ${i.required}`, `${i.running} of ${i.required}`) : ''], S.tech && [t('Cổng', 'Port'), i.port]]); },
  disk: s => { const m = s.metrics || {}; return diskChart() + kv([[t('Còn trống', 'Free'), has(m.disk_free_gb) ? App.gb(+m.disk_free_gb) : ''], [t('Tổng dung lượng', 'Total size'), has(m.disk_total_gb) ? App.gb(+m.disk_total_gb) : ''], [t('Cần ít nhất', 'Needed'), '20 GB']]); },
  backup: s => { const b = s.backup || {}, m = s.metrics || {}; return kv([[t('Ổ sao lưu', 'Backup disk'), b.disk_label || (b.enabled ? '' : t('chưa chọn', 'not chosen'))], [t('Lần tốt gần nhất', 'Last good backup'), b.last_ok_at ? when(b.last_ok_at) : t('chưa có', 'none yet')], b.enabled && [t('Lần tới', 'Next'), when(b.next_at)], b.enabled && [t('Còn trống', 'Free'), has(m.backup_free_gb) ? App.gb(+m.backup_free_gb) : '']]) + `<div class="acts"><button type="button" class="btn line" data-a="go:backup">${t('Mở trang Sao lưu', 'Open the backup page')}</button></div>`; },
};
function partPanel(p) {
  const st = Scene.state(p);
  return `<section class="pp"><h2>${st === 'ok' ? t('Không có việc gì cần làm ở đây', 'Nothing to do here') : st === 'off' ? t('Phần này chưa dùng', 'This part is not in use') : st === 'unknown' ? t('Chưa đo được phần này', 'This part could not be measured') : t('Phần này nên xem lại', 'This part deserves a look')}</h2>${PART[p](S.status)}</section>${notes(p)}`;
}
const back = () => `<button type="button" class="btn line close-sheet" data-a="whole">${ic('close', 20)}${t('Đóng', 'Close')}</button>`;

App.view('home', {
  title: () => t('Tổng quan', 'Overview'),
  get wide() { const v = guestView(); return !!(v && v.wide); },
  get part() { const v = guestView(); return (v && v.part) || null; },
  render() {
    const g = guestView(); if (g) return g.render();
    if (!S.status) return S.offline && App.panelOffline ? App.panelOffline() : `<section><h2>${S.offline ? t('Chưa kết nối được', 'No connection') : t('Đang đo', 'Measuring')}</h2><p class="dim">${S.offline ? t('Kiểm tra máy chủ đang bật và đường kết nối còn mở. Trang tự thử lại.', 'Check that the server is on and the connection is open. This page keeps trying.') : t('Mất vài giây.', 'This takes a few seconds.')}</p></section>`;
    if (App.unknown() && App.panelOffline) return App.panelOffline();
    const problems = App.issues().filter(i => i.severity !== 'info'), p = PART[S.sel] ? S.sel : null;
    if (App.unknown() && !problems.length) return `<section><h2>${t('Chưa có số đo mới', 'No fresh measurement')}</h2><p class="dim">${t('Immich có thể vẫn chạy bình thường. Trang này chỉ không đo được, nên không kết luận.', 'Immich may be running normally. This page cannot measure it, so it does not judge.')}</p></section>${notes()}${shortcuts()}`;
    if (p && !App.busy() && !problems.some(i => i.part === p)) return back() + partPanel(p);
    if (App.panelIssues && (problems.length || S.job)) return (S.sel || S.open ? back() : '') + App.panelIssues() + (S.sel ? '' : notes());
    if (problems.length) return `<section><h2>${t('Việc cần làm', 'To do')}</h2><ul class="rowlist notes">${problems.map(i => `<li><b>${esc(T(i.title))}</b><span>${esc(T(i.summary))}</span></li>`).join('')}</ul></section>`;
    return `${notes()}<section><h3>${t('Hoạt động gần đây', 'Recent activity')}</h3>${activity(4)}</section>${shortcuts()}`;
  },
  mounted(el) { const g = guestView(); if (g && g.mounted) g.mounted(el); },
});

/* ---------- narrow screens: a chosen part or problem opens as a sheet over the page ---------- */
const narrow = matchMedia('(max-width:1099.98px)');
let sheet = false, from = null, view = null;
App.onRender(() => {
  const root = document.documentElement, set = (k, v) => { if (root.dataset[k] !== v) root.dataset[k] = v; };
  set('guest', S.view === 'home' && guest() ? guest() : '');
  const now = narrow.matches && S.view === 'home' && !guest() && !!(S.sel || S.open);
  set('sheet', now ? '1' : '');
  if (now !== sheet) {
    sheet = now;
    /* While the sheet is up, what lies under it can be neither reached with Tab nor read aloud. */
    for (const id of ['#rail', '#stage']) App.$(id).inert = now;
    if (now) { from = document.activeElement && document.activeElement.id; App.$('#page').scrollTop = 0; const b = document.querySelector('#page .close-sheet'); (b || App.$('#page')).focus({ preventScroll: true }); }
    else if (from) { const e = document.getElementById(from); if (e) e.focus({ preventScroll: true }); from = null; }
  }
  if (view !== S.view) { if (view && narrow.matches) scrollTo(0, 0); view = S.view; }
});
narrow.addEventListener('change', () => App.render());
})();
