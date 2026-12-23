/* Update page: security fixes first and apart, then each component. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic;
const COMP = {
  immich: () => ['Immich', t('Phần mềm xem và lưu ảnh', 'The photo software')], ubuntu: () => ['Ubuntu', t('Hệ điều hành của máy chủ', 'The operating system')],
  docker: () => ['Docker', t('Phần mềm nền để chạy Immich', 'The software Immich runs in')], tailscale: () => ['Tailscale', t('Đường vào máy từ xa', 'Remote access')], tool: () => ['izz-immich', t('Công cụ và trang này', 'This tool and page')],
};
/* Components this page does not update itself. One command per line, never chained. */
const HOW = {
  ubuntu: () => [['sudo apt update', 'sudo apt upgrade'], t('Nếu máy hỏi, đọc rồi gõ Y. Có thể cần khởi động lại sau đó.', 'If it asks, read the question and type Y. A restart may be needed afterwards.')],
  docker: () => [['sudo apt update', 'sudo apt install --only-upgrade docker-ce docker-ce-cli containerd.io'], t('Immich có thể ngừng khoảng một phút khi Docker khởi động lại.', 'Immich may be down for about a minute while Docker restarts.')],
  tailscale: () => [['sudo tailscale update'], t('Nếu đang vào máy qua Tailscale, kết nối có thể rớt vài giây.', 'If you are connected through Tailscale, the connection may drop for a few seconds.')],
  tool: () => [['sudo izz-immich'], t('Mở công cụ trong terminal để cập nhật.', 'Open the tool in a terminal to update it.')],
  immich: () => [['sudo izz-immich'], t('Chọn Cập nhật Immich.', 'Choose Update Immich.')],
};
const major = v => { const m = /^v?(\d+)\./.exec(v || ''); return m ? +m[1] : null; };
const jump = u => u.id === 'immich' && !u.action && major(u.available) > major(u.current) && major(u.current) != null;
/* An update needs a fresh backup and a healthy server; these stand in the way. */
const NEED = /^(BACKUP_(OFF|DISK_OFFLINE|DISK_LOW|SUSPECT|CORRUPT|FAILED)|DISK_LOW)$/;
const blocker = id => id === 'tool' ? ['RESTORE_INTERRUPTED', 'UPDATE_UNVERIFIED'].map(App.issue).find(Boolean) : id === 'immich' ? App.problems().find(i => !i.security && (i.severity === 'critical' || NEED.test(i.code))) : null;

function offer(u) {
  const [name] = COMP[u.id](), b = blocker(u.id);
  if (jump(u)) return `<p>${t(`Immich v${major(u.available)} đổi cách lưu database, và chuyển đổi chỉ đi một chiều. izz-immich bản này chưa hỗ trợ lên v${major(u.available)}. Đừng tự sửa số phiên bản trong tệp cấu hình. Khi công cụ hỗ trợ, nút cập nhật sẽ hiện ở đây.`, `Immich v${major(u.available)} changes the database, and the conversion is one-way. This izz-immich does not support v${major(u.available)} yet. Do not change the version number by hand. The button appears here once it is supported.`)}</p>`;
  if (b) return `<p>${u.id === 'tool' ? t('Chưa cập nhật được. Phải xử lý xong việc đang dở trước:', 'Not possible yet. Unfinished work comes first:') : t('Chưa cập nhật được. Cập nhật cần một máy khoẻ và một bản sao lưu mới, nên sửa mục này trước:', 'Not possible yet. An update needs a healthy server and a fresh backup, so fix this first:')}</p><button type="button" class="btn line" id="up-why-${esc(u.id)}" data-a="issue:${esc(b.code)}">${esc(T(b.title))}${ic('right', 18)}</button>`;
  if (u.action && App.busy()) return `<p class="dim">${t('Cập nhật được khi việc đang chạy xong.', 'Available once the running job has finished.')}</p>`;
  if (u.action) return App.startBtn({ id: 'up-' + u.id, act: u.action, args: { version: u.id === 'tool' ? String(u.available).replace(/^v/, '') : u.available }, label: t(`Cập nhật ${name} lên ${u.available}`, `Update ${name} to ${u.available}`), kind: u.security ? '' : 'line' });
  const g = u.id === 'ubuntu' && (App.issue('PATCHES_PENDING') || {}).guide, [cmds, note] = HOW[u.id]();
  return g && g.command ? `<p>${esc(T(g.text))}</p>${App.cmd(g.command, 'up-c-' + u.id)}` : `<p class="dim">${t('Dán từng dòng vào terminal của máy chủ.', 'Paste each line into a terminal on the server.')}</p>${cmds.map((c, i) => App.cmd(c, `up-c-${u.id}-${i}`)).join('')}<p class="small dim">${note}</p>`;
}
const row = u => {
  const [name, what] = COMP[u.id]();
  const state = u.available ? (u.security && !jump(u) ? `<em class="warn">${t('Vá bảo mật', 'Security fix')}</em>` : jump(u) ? t('Thế hệ mới', 'New generation') : t('Có bản mới', 'New version')) : u.known ? t('Không có bản mới', 'Nothing new') : t('Không rõ', 'Unknown');
  return `<li class="up ${u.available ? 'on' : ''}" id="up-row-${u.id}"><div class="up-top"><div><b>${name}</b><span>${what}</span></div><p>${state}</p></div>${u.available ? `<dl class="up-v"><div><dt>${t('Đang dùng', 'In use')}</dt><dd>${esc(u.current || t('không rõ', 'unknown'))}</dd></div><div><dt>${t('Bản mới', 'New')}</dt><dd>${esc(u.available)}</dd></div></dl>${offer(u)}` : `<p class="small dim">${u.current ? esc(u.current) : t('Không rõ đang dùng bản nào', 'Version in use unknown')}</p>`}</li>`;
};

App.view('update', {
  title: () => t('Cập nhật', 'Updates'), part: 'immich',
  render() {
    const d = App.issueDetail(); if (d) return d;
    const s = S.status, job = App.panelJob(), page = (h, p, body) => `<div class="pg">${job}<section><h2 class="pg-h">${h}</h2>${p ? `<p class="dim">${p}</p>` : ''}</section>${body || ''}<div class="acts"><button type="button" class="btn line" id="up-again" data-a="refresh">${t('Kiểm tra lại', 'Check again')}</button></div></div>`;
    if (!s || S.offline || S.stale || !Array.isArray(s.updates)) return page(t('Không rõ có bản mới hay không', 'It is not known whether updates exist'), s ? t(`Số đo cuối lúc ${App.clock(s.measured_at)}. Trang này không kết luận khi chưa đo được.`, `Last measured at ${App.clock(s.measured_at)}. This page does not guess.`) : '');
    const own = { immich: (s.immich || {}).version, tool: s.tool_version };
    const all = Object.keys(COMP).filter(id => id !== 'immich' || s.installed !== false).map(id => { const u = s.updates.find(x => x.id === id); return u ? { ...u, known: true, available: u.available && u.available !== u.current ? u.available : null } : { id, current: own[id] || null, available: null, known: false }; });
    const sec = all.filter(u => u.available && u.security && !jump(u)), rest = all.filter(u => u.available && !sec.includes(u)), none = all.filter(u => !u.available), names = l => l.map(u => COMP[u.id]()[0]).join(', ');
    const bits = [[sec, t('Bản vá bảo mật, nên cài hôm nay', 'Security fixes, install today')], [rest, t('Bản mới khác, không gấp', 'Other new versions, no rush')], [none, sec.length || rest.length ? t('Còn lại', 'Everything else') : '']];
    return page(sec.length ? t(`Có bản vá bảo mật cho ${names(sec)}`, `Security fix for ${names(sec)}`) : rest.length ? t(`Có bản mới cho ${names(rest)}`, `New version of ${names(rest)}`) : all.every(u => u.known) ? t('Không có bản mới nào đang chờ', 'No updates are waiting') : t('Chưa thấy bản mới, nhưng có phần không rõ', 'Nothing new found, but some parts are unknown'),
      t(`Theo số đo lúc ${App.clock(s.measured_at)}.`, `As measured at ${App.clock(s.measured_at)}.`), bits.filter(b => b[0].length).map(([l, h]) => `<section>${h ? `<h3>${h}</h3>` : ''}<ul class="ups">${l.map(row).join('')}</ul></section>`).join(''));
  },
});
})();
