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
