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
