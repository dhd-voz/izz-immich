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
