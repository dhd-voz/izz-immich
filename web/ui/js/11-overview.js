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
/* Free space over the last days, with the 20 GB line. Plain numbers follow in words for those who cannot see it. */
function diskChart() {
  const d = ((S.history && S.history.disk) || []).filter(p => has(p[1])); if (d.length < 2) return '';
  const max = Math.max(40, ...d.map(p => +p[1])) * 1.1, t0 = d[0][0], span = d[d.length - 1][0] - t0 || 1, X = p => ((p[0] - t0) / span * 336).toFixed(1), Y = v => (120 - v / max * 120).toFixed(1), last = d[d.length - 1];
  return `<figure class="dchart"><figcaption>${t(`Dung lượng trống, ${d.length} ngày`, `Free space, ${d.length} days`)}</figcaption><svg viewBox="0 0 336 121" role="img" aria-label="${esc(t(`Từ ${App.gb(+d[0][1])} đến ${App.gb(+last[1])}. Thấp nhất ${App.gb(Math.min(...d.map(p => +p[1])))}.`, `From ${App.gb(+d[0][1])} to ${App.gb(+last[1])}. Lowest ${App.gb(Math.min(...d.map(p => +p[1])))}.`))}"><path class="lim" d="M0 ${Y(20)}H336"/><path class="cur" d="M${d.map(p => X(p) + ' ' + Y(+p[1])).join('L')}"/><circle cx="336" cy="${Y(+last[1])}" r="3.5"/></svg>
<p class="ends"><span>${esc(App.date(d[0][0]))}: ${esc(App.gb(+d[0][1]))}</span><span>${t('Vạch vàng: 20 GB', 'Dashed: 20 GB')}</span><span>${esc(App.gb(+last[1]))}</span></p></figure>`;
}
/* The health of every disk, in the order of the bays. "Not known" is said, because its light is green as long as nothing bad is reported. */
const HEALTH = { ok: ['ổn', 'good'], warn: ['nên xem', 'needs a look'], bad: ['sắp hỏng', 'failing'] };
const drives = s => { const d = Array.isArray(s.drives) ? s.drives : []; return d.length ? `<h3>${t('Sức khoẻ từng ổ', 'Health of each disk')}</h3>` + kv(d.map((x, i) => [esc(t(`Ổ ${i + 1}: `, `Disk ${i + 1}: `) + x.label + (has(x.size_gb) ? ', ' + App.gb(x.size_gb) : '')), HEALTH[x.health] ? t(...HEALTH[x.health]) : t('chưa đo được', 'not known')]), ' dl') : ''; };
const PART = {
  phone: s => `<p class="dim">${t('Ứng dụng Immich trên điện thoại gửi ảnh mới về máy này.', 'The Immich app on your phone sends new photos to this server.')}</p>${kv([[t('Điện thoại', 'Phones'), T(App.part('phone').fact)], [t('Địa chỉ Immich', 'Immich address'), link('immich') || '']])}<div class="acts"><button type="button" class="btn line" data-a="go:settings">${t('Thêm điện thoại', 'Add a phone')}</button></div>`,
  net: s => `<p class="dim">${t('Tailscale là đường riêng giữa điện thoại và máy. Không mở cổng nào ra Internet.', 'Tailscale is a private connection between your phone and the server. Nothing is open to the internet.')}</p>${kv([[t('Điện thoại', 'Phones'), T(App.part('phone').fact)], [t('Địa chỉ Immich', 'Immich address'), link('immich') || '']])}<div class="acts"><button type="button" class="btn line" data-a="go:settings">${t('Thiết lập truy cập từ xa', 'Remote access settings')}</button></div>`,
  immich: s => { const i = s.immich || {}; return kv([[t('Phiên bản', 'Version'), i.version], [t('Ảnh và video', 'Photos and videos'), has(i.assets) ? n0(i.assets) : ''], [t('Dịch vụ đang chạy', 'Services running'), has(i.running) && has(i.required) ? t(`${i.running} trên ${i.required}`, `${i.running} of ${i.required}`) : ''], S.tech && [t('Cổng', 'Port'), i.port]]) + (link('immich') ? `<div class="acts"><a class="btn" href="${esc(link('immich'))}" target="_blank" rel="noopener noreferrer">${t('Mở Immich', 'Open Immich')}${ic('open', 18)}</a><button type="button" class="btn line" data-a="go:update">${t('Xem bản cập nhật', 'View updates')}</button></div>` : ''); },
  disk: s => { const m = s.metrics || {}, free = m.disk_free_gb, total = m.disk_total_gb, low = !has(free) ? '' : free < 5 ? 'st-bad' : free < 20 ? 'st-warn' : ''; return `<div class="i-disk ${low}">${scale(has(free) ? free : null, has(total) ? total : 0, has(total) && total > 20 ? `<i class="need" data-x="${pct(20, total)}"></i>` : '')}<p class="ends"><span>${t('Vạch vàng: cần ít nhất 20 GB', 'Amber mark: 20 GB minimum')}</span></p></div>` + diskChart() + kv([[t('Đang dùng', 'Used'), has(free) && has(total) ? App.gb(total - free) : ''], [t('Tổng dung lượng', 'Total size'), has(total) ? App.gb(+total) : '']]) + drives(s); },
  backup: s => { const b = s.backup || {}, m = s.metrics || {}; return kv([[t('Ổ sao lưu', 'Backup disk'), b.disk_label || (b.enabled ? '' : t('chưa chọn', 'not chosen'))], [t('Lần tốt gần nhất', 'Last good backup'), b.last_ok_at ? when(b.last_ok_at) : t('chưa có', 'none yet')], b.enabled && [t('Lần tới', 'Next'), when(b.next_at)], b.enabled && [t('Còn trống', 'Free'), has(m.backup_free_gb) ? App.gb(+m.backup_free_gb) : '']]) + `<div class="acts"><button type="button" class="btn line" data-a="go:backup">${t('Mở trang Sao lưu', 'Go to Backup')}</button></div>`; },
  system: s => { const m = s.metrics || {}, h = s.host || {}, d = has(h.uptime_s) ? Math.floor(h.uptime_s / 86400) : null;
    return `<ul class="gauges">${gauge('i-temp', t('Nhiệt độ', 'Temperature'), has(m.temp_c) ? n0(m.temp_c) : null, '°C', m.temp_c, 100)}${gauge('i-cpu', 'CPU', has(m.cpu_pct) ? n0(m.cpu_pct) : null, '%', m.cpu_pct, 100)}${gauge('i-ram', 'RAM', has(m.ram_used_gb) ? App.num(m.ram_used_gb, 1) + (has(m.ram_total_gb) ? ' / ' + n0(m.ram_total_gb) : '') : null, 'GB', m.ram_used_gb, m.ram_total_gb)}</ul>`
      + kv([[t('Chạy liên tục', 'Uptime'), d == null ? '' : d ? t(`${d} ngày`, `${d} days`) : t('chưa tới 1 ngày', 'less than a day')], [t('Tên trên mạng', 'Network name'), h.name], [t('Hệ điều hành', 'Operating system'), h.os]]) + shortcuts(); },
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
/* The list under the controls: every part and every page, one line each. */
function listing() {
  const s = S.status || {}, lost = App.unknown() || !S.status, im = s.immich || {}, m = s.metrics || {}, bk = s.backup || {}, h = s.host || {}, q = lost ? t('chưa đo được', 'unknown') : null, up = s => s ? s.charAt(0).toUpperCase() + s.slice(1) : '';
  const col = p => { const st = lost ? '' : Scene.state(p); return st === 'bad' ? 'st-bad' : st === 'warn' ? 'st-warn' : ''; };
  const days = has(h.uptime_s) ? Math.floor(h.uptime_s / 86400) : null, net = App.part('net').state, ph = T(App.part('phone').fact);
  const rows = [
    ['immich', 'immich', t('Ảnh và video', 'Photos and videos'), q || (Scene.state('immich') === 'bad' ? 'Immich ' + T(App.part('immich').fact) : [has(im.assets) && n0(im.assets), im.version && 'Immich ' + im.version].filter(Boolean).join(', ')), 'part:immich', col('immich')],
    ['disk', 'disk', t('Ổ đĩa', 'Disks'), q || (has(m.disk_free_gb) ? t(`Còn ${App.gb(+m.disk_free_gb)}`, `${App.gb(+m.disk_free_gb)} free`) + (has(m.disk_total_gb) ? t(` trên ${App.gb(+m.disk_total_gb)}`, ` of ${App.gb(+m.disk_total_gb)}`) : '') : none()), 'part:disk', col('disk')],
    ['backup', 'backup', t('Sao lưu', 'Backup'), q || (!bk.enabled ? t('Chưa bật', 'Off') : App.issueOfPart('backup') ? T(App.part('backup').fact) : bk.last_ok_at ? t(`Xong lúc ${App.clock(bk.last_ok_at)} ${App.date(bk.last_ok_at)}`, `Done at ${App.clock(bk.last_ok_at)} ${App.date(bk.last_ok_at)}`) : t('Chưa có bản nào', 'None yet')), 'go:backup', col('backup')],
    ['net', 'net', t('Truy cập từ xa', 'Remote access'), q || (net === 'off' ? t('Chưa bật', 'Off') : 'Tailscale ' + T(App.part('net').fact) + (ph && net === 'ok' ? ', ' + ph.replace(/^(\d+) máy nối$/, '$1 điện thoại').replace(/^(\d+) (linked|connected)$/, (_, n) => n + (n === '1' ? ' phone' : ' phones')) : '')), 'part:net', col('net')],
    ['system', 'system', t('Máy chủ', 'Server'), q || [has(m.temp_c) && n0(m.temp_c) + ' °C', days != null && t(`chạy ${days} ngày`, `up ${days} days`)].filter(Boolean).join(', '), 'part:system', col('system')],
    ['settings', 'settings', t('Thiết lập', 'Settings'), t('Thiết bị, mã PIN, ngôn ngữ', 'Devices, PIN, language'), 'go:settings', ''],
    ['log', 'log', t('Nhật ký', 'Activity'), t('Việc đã làm trên máy', 'What was done on the server'), 'go:log', '']];
  return `<nav class="menu" aria-label="${t('Các mục', 'Sections')}"><ul>${rows.map(([id, i, name, sub, a, c]) => `<li><button type="button" class="mrow" id="row-${id}" data-a="${a}">${ic(i, 26)}<span><b>${name}</b>${sub ? `<span class="${c}">${esc(up(sub))}</span>` : ''}</span>${ic('right', 20)}</button></li>`).join('')}</ul></nav>`;
}

App.view('home', {
  title: () => t('Máy ở nhà', 'Home server'),
  get wide() { const v = guestView(); return !!(v && v.wide); },
  get part() { const v = guestView(); return (v && v.part) || null; },
  render() {
    const g = guestView(); if (g) return g.render();
    if (!S.status) return `<section><h2>${S.offline ? t('Chưa kết nối được', 'No connection') : t('Đang đo', 'Checking')}</h2><p class="dim">${S.offline ? t('Kiểm tra máy chủ đang bật và đường kết nối còn mở. Trang tự thử lại.', 'Make sure the server is on and you\'re connected. This page keeps trying.') : t('Mất vài giây.', 'This takes a few seconds.')}</p></section>`;
    /* Work goes on at the server while this page is cut off, so its progress stays on screen. */
    if (App.unknown() && App.busy() && App.panelIssues) return App.panelIssues() + (App.offlineHTML ? App.offlineHTML() : '') + listing();
    const problems = App.issues().filter(i => i.severity !== 'info'), p = PART[S.sel] ? S.sel : null;
    if (App.unknown() && App.panelOffline) return App.panelOffline() + (p || S.open ? '' : listing());
    if (App.unknown() && !problems.length) return `<section><h2>${t('Chưa có số đo mới', 'No recent check')}</h2><p class="dim">${t('Immich có thể vẫn chạy bình thường. Trang này chỉ không đo được, nên không kết luận.', 'Immich may be running fine. This page just can\'t tell right now.')}</p></section>${notes()}${shortcuts()}`;
    if (App.issueDetail && App.issueDetail()) return App.issueDetail() + (S.sel === 'disk' ? drives(S.status) : '');
    if (p) return (problems.some(i => i.part === p) ? App.issueRows(problems.filter(i => i.part === p)) : '') + partPanel(p);
    return (App.panelIssues && (problems.length || S.job) ? App.panelIssues() : '') + security() + notes() + listing();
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
