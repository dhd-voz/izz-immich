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
