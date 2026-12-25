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
