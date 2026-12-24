/* Pairing a device with the one-time code, then the first PIN. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, esc = App.esc, K = App.kit;
const F = { busy: false, err: '', bad: '', pinErr: '', pinBusy: false, lockedAt: 0 };

const guess = () => {
  const u = navigator.userAgent, m = /iPhone/.test(u) ? 'iPhone' : /iPad/.test(u) ? 'iPad' : /Android/.test(u) ? (/Mobile/.test(u) ? t('Điện thoại Android', 'Android phone') : t('Máy tính bảng Android', 'Android tablet')) : /Windows/.test(u) ? t('Máy tính Windows', 'Windows computer') : /Mac OS/.test(u) ? t('Máy Mac', 'Mac') : /Linux/.test(u) ? t('Máy tính Linux', 'Linux computer') : '';
  return m;
};

/* What went wrong with the code. The server's own text is the fallback for codes this page does not know. */
function why(e) {
  const c = String((e && e.code) || '');
  if (/LOCK|TOO_MANY|RATE/.test(c)) { F.lockedAt = Date.now(); return t('Nhập sai quá nhiều lần nên mã này đã bị huỷ. Đợi vài phút, chạy lại lệnh ở trên để lấy mã mới.', 'Too many wrong tries, so this code is void. Wait a few minutes, then run the command again for a new one.'); }
  if (/EXPIR/.test(c)) return t('Mã đã hết hạn sau 10 phút. Chạy lại lệnh ở trên để lấy mã mới.', 'The code expired after 10 minutes. Run the command again for a new one.');
  if (/CODE|PAIR/.test(c)) return t('Mã không đúng hoặc đã hết hạn. Nhập lại từng ký tự, hoặc chạy lại lệnh ở trên để lấy mã mới.', 'Wrong or expired code. Type it again, or run the command again for a new one.');
  if (S.offline) return t('Không nối được tới máy chủ, nên chưa ghép.', 'The server cannot be reached, so nothing was paired.');
  return K.err(e);
}

/* The same rule as the helper: six digits, not all equal, not a run up or down. */
const weak = p => !/^\d{6}$/.test(p) ? 'len' : /^(\d)\1{5}$/.test(p) ? 'same' : [1, -1].some(d => [...p].every((c, i) => !i || +c === +p[i - 1] + d)) ? 'run' : '';
App.kit.pinWeak = weak;
const PINMSG = { len: () => t('Mã PIN cần đủ 6 số.', 'The PIN needs 6 digits.'), same: () => t('Sáu số giống nhau quá dễ đoán. Chọn số khác.', 'Six equal digits are too easy to guess. Choose another.'), run: () => t('Dãy số liền nhau như 123456 quá dễ đoán. Chọn số khác.', 'A run such as 123456 is too easy to guess. Choose another.'), diff: () => t('Hai lần nhập chưa giống nhau. Nhập lại.', 'The two entries differ. Type them again.') };

K.pinForm = later => `<form class="pr-form" id="pin-form" novalidate>
  <p>${t('Trang hỏi mã này trước những việc khó quay lại, như cài đặt và cập nhật Immich. Xem tình trạng thì không cần.', 'The page asks for it before work that is hard to undo, such as installing or updating Immich. Looking around does not need it.')}</p>
  <p class="dim">${t('Mã này chỉ dùng ở đây, không phải mật khẩu Immich hay mật khẩu máy.', 'It is used only here. It is neither your Immich password nor the password of the server.')}</p>
  <div class="field"><label for="pin-1">${t('Mã PIN 6 số', '6-digit PIN')}</label><input id="pin-1" data-keep type="password" inputmode="numeric" pattern="[0-9]*" maxlength="6" autocomplete="off" class="pr-pin" aria-describedby="pin-hint pin-err" ${F.pinErr ? 'aria-invalid="true"' : ''}></div>
  <div class="field"><label for="pin-2">${t('Nhập lại', 'Type it again')}</label><input id="pin-2" data-keep type="password" inputmode="numeric" pattern="[0-9]*" maxlength="6" autocomplete="off" class="pr-pin" aria-describedby="pin-err" ${F.pinErr ? 'aria-invalid="true"' : ''}></div>
  <p id="pin-hint" class="dim small">${t('Đừng chọn 111111 hay 123456. Quên thì đặt lại bằng lệnh trên máy chủ.', 'Avoid 111111 and 123456. If you forget it, reset it with a command on the server.')}</p>
  <p id="pin-err" class="pr-err" role="alert">${esc(F.pinErr)}</p>
  <div class="acts"><button class="btn" id="pin-save" ${F.pinBusy ? 'disabled' : ''}>${F.pinBusy ? t('Đang lưu', 'Saving') : t('Lưu mã PIN', 'Save the PIN')}</button>${later ? `<button type="button" class="btn line" id="pin-later" data-a="pair.later">${t('Để sau', 'Later')}</button>` : ''}</div></form>`;

const step = () => S.session && S.session.paired ? (S.session.pin_set === false ? 'pin' : 'done') : 'code';
App.view('pair', {
  title: () => t('Ghép thiết bị', 'Pair this device'),
  head: () => ({ code: () => [t('Ghép thiết bị này', 'Pair this device'), t('Trang này điều khiển máy chủ ảnh ở nhà bạn. Chỉ thiết bị đã ghép mới vào được.', 'This page controls the photo server in your home. Only paired devices get in.')], pin: () => [t('Đặt mã PIN', 'Set a PIN'), t('Đã ghép xong. Còn một mã để giữ những việc quan trọng.', 'Paired. One more code to guard the important actions.')], done: () => [t('Thiết bị này đã ghép', 'This device is paired'), ''] })[step()](),
  render() {
    const st = step();
    if (st === 'done') return `<div class="x-page pr"><p>${t('Bạn không cần ghép lại.', 'There is no need to pair again.')}</p><div class="acts"><button type="button" class="btn" id="pr-home" data-a="go:home">${t('Tới Tổng quan', 'Go to the overview')}</button></div></div>`;
    if (st === 'pin') return `<div class="x-page pr"><h2>${t('Chọn 6 số', 'Choose 6 digits')}</h2>${K.pinForm(true)}</div>`;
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
async function pin() {
  const a = K.keep['pin-1'] || '', b = K.keep['pin-2'] || '', w = weak(a) || (a !== b ? 'diff' : '');
  const no = msg => { F.pinBusy = false; F.pinErr = msg; delete K.keep['pin-2']; if (w !== 'diff') delete K.keep['pin-1']; for (const i of ['pin-1', 'pin-2']) { const el = document.getElementById(i); if (el) el.value = K.keep[i] || ''; } App.render(); setTimeout(() => { const el = document.getElementById(w === 'diff' ? 'pin-2' : 'pin-1'); if (el) el.focus(); }, 30); };
  if (w) return no(PINMSG[w]());
  F.pinBusy = true; F.pinErr = ''; App.render();
  try {
    await App.data.setPin(a); delete K.keep['pin-1']; delete K.keep['pin-2']; F.pinBusy = false; if (S.session) S.session.pin_set = true;
    App.toast(t('Đã lưu mã PIN.', 'PIN saved.')); if (S.view === 'pair') App.go('home'); else App.render();
  } catch (e) { no(e && e.code === 'PIN_WEAK' ? t('Mã này dễ đoán. Chọn 6 số khác.', 'This PIN is easy to guess. Choose another.') : K.err(e)); }
}
document.addEventListener('submit', e => { if (e.target.id === 'pair-form') { e.preventDefault(); if (!F.busy) pair(); } else if (e.target.id === 'pin-form') { e.preventDefault(); if (!F.pinBusy) pin(); } });
document.addEventListener('input', e => { if (/^pin-[12]$/.test(e.target.id)) { const v = e.target.value.replace(/\D/g, ''); if (v !== e.target.value) { e.target.value = v; K.keep[e.target.id] = v; } } });
App.on('pair.later', () => { delete K.keep['pin-1']; delete K.keep['pin-2']; F.pinErr = ''; App.go('home'); });
})();
