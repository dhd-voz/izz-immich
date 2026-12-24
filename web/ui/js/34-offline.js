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
    [t('Xem máy chủ có đang bật không', 'Check that the server is on'), t('Đèn nguồn sáng, dây mạng còn cắm.', 'Power light on, network cable plugged in.')],
    [t('Mở lại cửa sổ nối trên máy tính này', 'Open the connection window on this computer again'), t('Dán lại đúng khối lệnh bạn đã dùng lần đầu vào PowerShell hoặc Terminal. Nếu bạn tự nối bằng tay, thay phần viết hoa rồi chạy:', 'Paste the same block you used the first time into PowerShell or Terminal. If you connect by hand, replace the capitals and run:'), K.cmd('ssh -N -L 8686:127.0.0.1:8686 -L 2283:127.0.0.1:2283 TEN@DIA-CHI-MAY-CHU'.replace('TEN@DIA-CHI-MAY-CHU', t('TEN@DIA-CHI-MAY-CHU', 'USER@SERVER-ADDRESS')))],
    [t('Để yên trang này', 'Leave this page open'), t('Nối được là trang tự cập nhật, không cần tải lại.', 'It updates by itself once connected; no need to reload.')],
  ] : [
    [t('Bật Tailscale trên thiết bị này', 'Turn on Tailscale on this device'), t('Mở ứng dụng Tailscale, kiểm tra đang nối và đúng tài khoản.', 'Open the Tailscale app and check that it is connected with the right account.')],
    [t('Xem máy chủ có đang bật không', 'Check that the server is on'), t('Đèn nguồn sáng, dây mạng còn cắm.', 'Power light on, network cable plugged in.')],
    [t('Để yên trang này', 'Leave this page open'), t('Nối được là trang tự cập nhật, không cần tải lại.', 'It updates by itself once connected; no need to reload.')],
  ];
  return `<ol class="su-how">${steps.map(([a, b, c]) => `<li><strong>${a}</strong><span>${b}</span>${c || ''}</li>`).join('')}</ol>`;
}
const when = () => measured() ? t(`Số đo cuối lúc ${App.clock(measured())} ${App.date(measured())}`, `Last measured at ${App.clock(measured())} ${App.date(measured())}`) + ', <span data-of="ago"></span>.' : t('Chưa có số đo nào.', 'Nothing has been measured yet.');

App.offlineHTML = () => {
  const k = kind(); if (!k) return '';
  if (k === 'stale') return `<section class="of" aria-labelledby="of-h"><h2 id="of-h">${App.ic('alert', 24)}${t('Không rõ tình trạng', 'State unknown')}</h2><p>${t('Máy chủ còn trả lời, nhưng số đo đã cũ. Các con số bên dưới có thể không còn đúng.', 'The server answers, but its measurements are old. The numbers below may be wrong.')}</p><p class="dim">${when()}</p><div class="acts"><button type="button" class="btn" id="of-now" data-a="of.now">${t('Đo lại', 'Measure again')}</button></div>
    <details class="su-more"><summary>${t('Vẫn không có số đo mới?', 'Still nothing new?')}</summary><p>${t('Chạy lệnh này trên máy chủ để khởi động lại phần đo. Immich không bị ảnh hưởng.', 'Run this on the server to restart the measuring part. Immich is not affected.')}</p>${K.cmd('sudo systemctl restart izz-immich-collector.service')}</details></section>`;
  const boot = rebooting();
  return `<section class="of" aria-labelledby="of-h"><h2 id="of-h">${App.ic('alert', 24)}${boot ? t('Đang chờ máy khởi động lại', 'Waiting for the server to restart') : t('Mất kết nối, không rõ tình trạng', 'Connection lost, state unknown')}</h2>
    <p>${boot ? t('Thường mất 1 đến 3 phút.', 'This usually takes 1 to 3 minutes.') : App.busy() ? t('Việc đang làm chạy riêng trên máy chủ, không dừng vì trang này mất kết nối.', 'The running work is separate from this page and does not stop when the connection drops.') : t('Mất kết nối chưa có nghĩa là máy hỏng. Thường là đường nối từ thiết bị này bị ngắt.', 'This does not mean that the server is broken. Usually the link from this device was cut.')}</p>
    <p class="dim">${when()}</p>
    <div class="acts of-acts"><button type="button" class="btn" id="of-now" data-a="of.now">${t('Thử nối lại', 'Try again now')}</button><span class="dim small" data-of="next"></span></div>
    <h3>${t('Nếu mãi chưa nối được', 'If it does not come back')}</h3>${how()}</section>`;
};

/* Words that change every second are written straight into their element, so the page is not redrawn and focus stays where it is. */
const put = (sel, text) => { for (const el of document.querySelectorAll(sel)) if (el.textContent !== text) el.textContent = text; };
const age = () => S.offline && S.age == null && measured() ? Date.now() / 1000 - measured() : S.age;
function words() {
  const a = age(); put('[data-of="ago"]', a == null ? t('không rõ bao lâu', 'age unknown') : App.ago(a < 60 ? a : Math.floor(a / 60) * 60));
  put('[data-of="next"]', R.busy ? t('Đang thử nối', 'Trying now') : t(`Tự thử lại sau ${R.left} giây`, `Next try in ${R.left} s`));
}
App.onRender(() => {
  const k = kind(); document.documentElement.dataset.lost = k;
  if (k && !R.was) { R.wait = R.left = 3; App.say(k === 'offline' ? t('Mất kết nối. Không rõ tình trạng máy chủ.', 'Connection lost. The state of the server is unknown.') : t('Số đo đã cũ. Không rõ tình trạng máy chủ.', 'Measurements are old. The state of the server is unknown.')); }
  if (!k && R.was) App.toast(R.was === 'offline' ? t('Đã nối lại với máy chủ.', 'Connected to the server again.') : t('Đã có số đo mới.', 'Fresh measurements arrived.'));
  R.was = k; if (k) words();
});
async function attempt(asked) {
  if (R.busy) return; R.busy = true; words();
  try { await App.data.refresh(); } catch { /* still away: the notice already says so, and the next try is scheduled */ }
  R.busy = false; R.wait = asked ? 3 : Math.min(MAX, Math.round(R.wait * 1.6)); R.left = R.wait; words(); App.render();
  if (asked && kind()) App.toast(kind() === 'offline' ? t('Vẫn chưa nối được.', 'Still not connected.') : t('Chưa có số đo mới.', 'No new measurement yet.'));
}
setInterval(() => { if (kind() !== 'offline' || R.busy || document.hidden) return; if (--R.left <= 0) attempt(false); else words(); }, 1000);
addEventListener('online', () => { if (S.offline) attempt(false); });
document.addEventListener('visibilitychange', () => { if (!document.hidden && S.offline) attempt(false); });
App.on('of.now', () => attempt(true));

/* The overview has no old content worth keeping: it asks for this panel instead of its own.
   The server may also be reachable while Docker or Immich could not be measured; then the detectors say what is missing. */
App.panelOffline = () => App.offlineHTML() || (App.issues().length && App.panelIssues ? App.panelIssues() : `<section class="of"><h2>${App.ic('alert', 24)}${t('Không rõ tình trạng', 'State unknown')}</h2><p>${t('Máy chủ trả lời nhưng chưa đo được Docker hoặc Immich, nên trang không kết luận.', 'The server answers, but Docker or Immich could not be measured, so this page does not judge.')}</p><div class="acts"><button type="button" class="btn" id="of-now" data-a="of.now">${t('Đo lại', 'Measure again')}</button></div></section>`);
/* This file is loaded after every view, so no page can forget the notice. Pairing without a device has no measurement to doubt. */
for (const [name, v] of Object.entries(App.views)) { if (name === 'home') continue; const own = v.render; v.render = () => { const h = App.offlineHTML(); return h ? h + `<div class="of-old" data-view="${esc(name)}">${own()}</div>` : own(); }; }
/* Views may bring their own words for the stage. When the state is unknown, the overview line of 11-overview.js speaks instead. */
const head = App.regions.head;
App.region('head', () => { const v = App.views[K.shown()]; if (!v || !v.head || (kind() && K.shown() !== 'pair')) return head ? head() : `<h1>${App.unknown() ? t('Không rõ tình trạng', 'State unknown') : ''}</h1>`; const [a, b] = v.head(); return `${App.backHTML()}<div class="su-head"><h1>${esc(a)}</h1>${b ? `<p>${esc(b)}</p>` : ''}</div>`; });
})();
