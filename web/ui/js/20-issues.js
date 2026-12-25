/* Problems: the list in root-cause order, one problem in detail, and in plain words what each repair does.
   App.s.open holds the code of the problem being read, or "@job" while the running job is being read. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic;

/* What a button does and what it leaves alone. Shown before anything starts; keep it as true as docs/CONTRACT.md section 3. */
const DO = {
  'docker.start': () => [t('Bật lại Docker, phần mềm nền mà Immich cần để chạy.', 'Restarts Docker, the software that runs Immich.'), t('Ảnh và phiên bản Immich.', 'Your photos and the Immich version.')],
  'immich.start': () => [t('Khởi động các dịch vụ đang thiếu, đúng phiên bản đang dùng.', 'Starts the stopped Immich services. The version stays the same.'), t('Ảnh và phiên bản Immich. Không cập nhật gì.', 'Your photos and the Immich version. Nothing is updated.')],
  'immich.repair': () => [t('Tạo lại các dịch vụ của Immich, đúng phiên bản đang dùng, và tải image còn thiếu. Nếu lần cập nhật trước còn dở thì dùng phiên bản của lần cập nhật đó, và database có thể được chuyển đổi, không quay lại được.', 'Recreates the Immich services and downloads missing images. The version stays the same. If an earlier update didn\'t finish, it uses the version of that update, and the database may be converted, which can\'t be undone.'), t('Tệp ảnh gốc và bản sao lưu.', 'Your original photo files and your backups.')],
  'disk.clean': () => [t('Xoá image Docker không dùng, rút nhật ký hệ thống còn khoảng 500 MB và xoá bộ đệm gói cài đặt (apt).', 'Removes unused Docker images, trims the system logs to about 500 MB and empties the package cache (apt).'), t('Ảnh, video, database và bản sao lưu.', 'Your photos, videos, database and backups.')],
  'data.mount': () => [t('Dừng Immich, gắn đúng ổ chứa ảnh, rồi chạy lại.', 'Stops Immich, reconnects the right photo disk, then starts Immich again.'), t('Tệp trên ổ. Không định dạng, không di chuyển gì.', 'The files on the disk. Nothing is formatted or moved.')],
  'backup.run': () => [t('Chép database, ảnh mới và cấu hình sang ổ sao lưu. Xoá các bộ sao lưu quá hạn, luôn giữ những bộ tốt mới nhất.', 'Copies the database, new photos and settings to the backup disk. Deletes expired backups, but always keeps the latest good ones.'), t('Ảnh gốc, chỉ đọc.', 'Your original photos. They are only read.')],
  'backup.mount': () => [t('Tìm và gắn lại đúng ổ sao lưu đã đăng ký.', 'Finds and reconnects your backup disk.'), t('Các ổ khác. Không định dạng ổ nào.', 'Your other disks. Nothing is formatted.')],
  'backup.timer': () => [t('Bật lại lịch sao lưu mỗi đêm. Nếu đã lỡ một đêm, máy có thể sao lưu bù ngay.', 'Turns nightly backups back on. If a night was missed, a backup may start right away.'), t('Ảnh gốc, chỉ đọc.', 'Your original photos. They are only read.')],
  'backup.setup': () => [t('Sao lưu mỗi đêm vào ổ đã chọn. Nếu đang dùng ổ sao lưu khác, ổ cũ thôi được dùng.', 'Backs up every night to the chosen disk. If you use another backup disk now, it will no longer be used.'), t('Tệp đang có trên ổ mới và dữ liệu trên ổ cũ. Không định dạng ổ nào.', 'The files on the new disk and everything on the old one. No disk is formatted.')],
  'backup.verify': () => [t('Đọc lại từng tệp sao lưu và so mã băm. Tệp hỏng trên ổ sao lưu chỉ được thay khi đã chứng minh ảnh gốc còn đúng, và tệp hỏng vẫn được giữ lại.', 'Reads every backup file to make sure it\'s intact. A damaged file on the backup disk is replaced only when your original is proven good, and the damaged file is kept.'), t('Ảnh gốc và database đang dùng.', 'Your original photos and the live database.')],
  'backup.restoretest': () => [t('Nạp bản sao mới nhất vào một database tạm, đếm ảnh, đối chiếu với tệp ảnh trên ổ sao lưu, rồi xoá database tạm. Cần chỗ trống tạm thời.', 'Loads the latest backup into a temporary database, counts the photos, compares them with the photo files on the backup disk, then cleans up. Needs some free space for a while.'), t('Ảnh và database đang dùng.', 'Your photos and the live database.')],
  'system.update': () => [t('Cài các bản cập nhật đang chờ của Ubuntu, Docker hoặc Tailscale, rồi đo lại. Tệp cấu hình bạn đã sửa được giữ nguyên. Khi Docker khởi động lại, Immich ngừng khoảng một phút.', 'Installs the waiting updates for Ubuntu, Docker or Tailscale, then checks the result. Settings files you changed are kept. If Docker restarts, Immich is offline for about a minute.'), t('Ảnh, database và bản sao lưu. Không lên đời Ubuntu, không gỡ gói nào, không tự khởi động lại máy.', 'Your photos, database and backups. No new Ubuntu release, no packages removed, and the server never restarts by itself.')],
  'immich.update': () => [t('Sao lưu trước, rồi cập nhật Immich và đếm lại ảnh. Database có thể được chuyển đổi một chiều: muốn về bản cũ thì phải khôi phục bản sao lưu.', 'Makes a backup, updates Immich, then checks that every photo is still there. The database may be converted, and that only goes one way: to go back, you restore the backup.'), t('Tệp ảnh gốc.', 'Your original photo files.')],
  'immich.setup': () => [t('Cài Docker và Immich, gắn ổ đã chọn và lưu ảnh ở đó.', 'Installs Docker and Immich, connects the disk you chose and keeps your photos there.'), t('Dữ liệu đang có trên các ổ. Không định dạng ổ nào.', 'The data already on your disks. No disk is formatted.')],
  'tailscale.up': () => [t('Lấy liên kết để bạn đăng nhập Tailscale.', 'Gets you a link to sign in to Tailscale.'), t('Ảnh, database và cổng ra Internet.', 'Your photos and database. Nothing is opened to the internet.')],
  'tailscale.serve': () => [t('Tạo địa chỉ riêng có HTTPS cho Immich, chỉ thiết bị trong Tailscale của bạn mở được. Tên máy sẽ được ghi vào danh bạ chứng chỉ công khai, ai cũng xem được.', 'Creates a private, secure address for Immich that only your Tailscale devices can open. The machine\'s name goes into the public certificate log, which anyone can read.'), t('Cổng ra Internet, vẫn đóng.', 'Your router. Nothing is opened to the internet.')],
  'tool.update': () => [t('Tải bản izz-immich mới, kiểm chữ ký rồi mới đổi. Trang này khởi động lại và mất kết nối vài giây.', 'Downloads the new izz-immich and checks its signature before switching. This page restarts and disconnects for a few seconds.'), t('Immich, ảnh và database.', 'Immich, your photos and the database.')],
};
App.does = id => (Object.hasOwn(DO, id) ? DO[id]() : ['', '']);

const level = i => i.severity === 'critical' ? ['crit', i.security ? t('Cần sửa, về bảo mật', 'Security: fix now') : t('Cần sửa', 'Fix now')]
  : i.severity === 'warning' ? ['warn', i.security ? t('Nên xem, về bảo mật', 'Security: update soon') : t('Nên xem', 'Needs attention')]
  : ['info', /_UNKNOWN$/.test(i.code) ? t('Chưa đo được', 'Unknown') : t('Thông tin', 'Info')];
const dot = c => `<i class="lv-dot ${c}" aria-hidden="true">${c === 'crit' ? ic('alert', 16) : ''}</i>`;

/* ---------- order ---------- */
const causes = i => (i.blocked_by || []).filter(c => c !== i.code).map(App.issue).filter(Boolean);
/* The first cause that waits for nothing else. If the data goes round in a circle, a problem is its own cause: its button must stay reachable. */
function rootOf(i) {
  const seen = new Set([i.code]); let c = i;
  for (let n = causes(c)[0]; n; n = causes(c)[0]) { if (seen.has(n.code)) return i; seen.add(n.code); c = n; }
  return c;
}
/* Causes before what they cause; otherwise the order of the server. */
function ordered(list) {
  const out = [], done = new Set();
  const visit = i => { if (done.has(i.code)) return; done.add(i.code); causes(i).forEach(visit); if (list.includes(i)) out.push(i); };
  list.forEach(visit); return out;
}
const problems = () => ordered(App.issues().filter(i => i.severity !== 'info'));
App.problems = problems;

/* ---------- small shared pieces ---------- */
App.cmd = (command, id) => `<div class="cmdbox"><code>${esc(command)}</code><button type="button" ${id ? `id="${id}"` : ''} data-a="copy" data-copy="${esc(command)}" aria-label="${esc(t('Chép lệnh ', 'Copy ') + command)}">${ic('copy', 18)}${t('Chép', 'Copy')}</button></div>`;
/* One look for every button that starts work. While its plan is being fetched it says so. */
App.startBtn = ({ id, act, args = {}, label, kind = '' }) => `<button type="button" class="btn ${kind}" id="${esc(id)}" data-a="start:${esc(act)}" data-args="${esc(JSON.stringify(args || {}))}" ${App.starting === id ? 'aria-busy="true"' : ''}>${App.starting === id ? t('Đang chuẩn bị', 'Preparing') : esc(label)}</button>`;

/* One line per problem. It is named after what will be done about it; the problem itself stands below. */
const ICON = { phone: 'phone', net: 'net', immich: 'immich', disk: 'disk', backup: 'backup' };
function row(i, dep, named) {
  const [c, word] = level(i), going = App.busy() && i.action && S.job.job.action === i.action.id, act = !named && i.action && T(i.action.label);
  const sub = esc(act ? T(i.title) : T(i.summary)).replace(/\.$/, '');
  return `<button type="button" class="mrow iss-row" id="iss-${esc(i.code)}" data-a="issue:${esc(i.code)}">${going ? ic('spin', 26, 'turn') : ic(ICON[i.part] || 'system', 26, 'l-' + c)}<span class="iss-tx"><b>${esc(act || T(i.title))}</b><span><em class="${c}">${going ? t('Đang sửa', 'Being fixed') : word}</em>${sub ? '. ' + sub : ''}</span>${dep ? `<span class="sr">${t('Làm sau mục phía trên', 'Do this after the one above')}</span>` : ''}</span>${ic('right', 20)}</button>`;
}
/* The one repair to do now: what is wrong, what the button does, what it leaves alone. */
function hero(i) {
  const [c, word] = level(i), a = i.action, [does, safe] = a ? App.does(a.id) : ['', ''], text = does ? `${does} ${t('Không động tới: ', 'Not touched: ')}${safe.charAt(0).toLowerCase() + safe.slice(1)}` : esc(T(i.summary));
  return `<section class="hero"><button type="button" class="hero-t" id="iss-${esc(i.code)}" data-a="issue:${esc(i.code)}"><em class="${c}">${word}</em><span><b>${esc(T(i.title))}</b>${ic('right', 20)}</span></button><p>${text}</p>
${a ? App.startBtn({ id: 'fix-' + i.code, act: a.id, args: a.args, label: T(a.label), kind: 'big ' + (i.severity === 'critical' ? 'fix' : '') }) : `<button type="button" class="btn big" data-a="issue:${esc(i.code)}">${t('Xem cách sửa', 'See how to fix it')}</button>`}</section>`;
}
/* What a cause brings with it hangs under it on one line. */
App.issueRows = (list, named = true) => {
  const all = ordered(list), g = [];
  for (const i of all) { const r = rootOf(i), h = r !== i && g.find(x => x.root === r); if (h) h.deps.push(i); else g.push({ root: i, deps: [] }); }
  return `<ol class="iss">${g.map(x => `<li>${row(x.root, false, named)}${x.deps.length ? `<ol class="iss-deps">${x.deps.map(d => `<li>${row(d, true)}</li>`).join('')}</ol>` : ''}</li>`).join('')}</ol>`;
};

/* ---------- one problem ---------- */
function detail(i) {
  const [c, word] = level(i), root = rootOf(i), a = i.action, ev = i.evidence || [], [does, safe] = a ? App.does(a.id) : ['', ''];
  let act;
  if (root !== i) act = `<h3>${t('Sửa nguyên nhân trước', 'Fix the cause first')}</h3><p>${t('Mục này do một mục khác gây ra. Sửa riêng nó lúc này sẽ hỏng lại.', 'Another problem is causing this one. Fix that first, or this will come back.')}</p><button type="button" class="btn" id="iss-root" data-a="issue:${esc(root.code)}">${esc(T(root.title))}${ic('right', 18)}</button>`;
  else if (a && App.busy()) act = `<p>${t('Đang có việc khác chạy. Sửa được mục này khi việc đó xong.', 'Something else is running. You can fix this when it\'s done.')}</p><button type="button" class="btn line" id="iss-job" data-a="job-open">${t('Xem việc đang chạy', 'View progress')}</button>`;
  else if (a) act = `${does ? `<dl class="does"><dt>${t('Nút này sẽ', 'What this does')}</dt><dd>${does}</dd><dt>${t('Không động tới', 'Not touched')}</dt><dd>${safe}</dd></dl>` : ''}${App.startBtn({ id: 'fix-' + i.code, act: a.id, args: a.args, label: T(a.label), kind: i.severity === 'critical' ? 'fix' : '' })}${a.risk && a.risk !== 'low' ? `<p class="small dim">${t('Bạn sẽ được xem trước rồi mới xác nhận.', 'You\'ll see the details before anything starts.')}</p>` : ''}`;
  else {
    const g = i.guide || { text: { vi: 'Trang này chưa sửa được mục này. Mở terminal của máy chủ, chạy lệnh dưới và chọn Kiểm tra tình trạng máy.', en: 'This page cannot fix this. Open a terminal on the server, run the command below and choose Check machine health.' }, command: 'sudo izz-immich' };
    act = `<h3>${t('Cách sửa', 'How to fix it')}</h3><p>${esc(T(g.text))}</p>${g.command ? App.cmd(g.command, 'iss-copy') + `<p class="small dim">${t('Dán vào terminal của máy chủ rồi bấm Enter.', 'Paste this into a terminal on the server and press Enter.')}</p>` : ''}`;
  }
  return `<article class="iss-d"><p class="lv">${dot(c)}<em class="${c}">${word}</em></p><h2 id="iss-h" tabindex="-1">${esc(T(i.title))}</h2>${i.summary ? `<p class="dim">${esc(T(i.summary))}</p>` : ''}
${T(i.why) ? `<h3>${t('Vì sao', 'Why')}</h3><p>${esc(T(i.why))}</p>` : ''}
${ev.length ? `<h3>${t('Máy đo được', 'What the server found')}</h3><dl class="meas">${ev.map(e => `<div><dt>${esc(T(e.label))}</dt><dd>${esc(e.value ?? t('không rõ', 'unknown'))}</dd></div>`).join('')}</dl>` : ''}
<div class="iss-act">${act}</div>${S.tech && i.tech ? `<h3>${t('Dữ liệu thô', 'Raw data')}</h3><pre tabindex="0">${esc(i.tech)}</pre>` : ''}</article>`;
}
/* The problem being read: opened from the list, or the only one of the part selected in the scene. */
function current() {
  const i = S.open && App.issue(S.open); if (i) return i;
  if (S.view !== 'home' || !S.sel || S.open || App.busy()) return null;
  const l = problems().filter(x => x.part === S.sel); return l.length === 1 ? l[0] : null;
}
App.issueDetail = () => { const i = current(); return i ? detail(i) : ''; };

const flat = list => `<ol class="iss">${list.map(i => `<li>${row(i, rootOf(i) !== i)}</li>`).join('')}</ol>`;
App.panelIssues = () => {
  const d = App.issueDetail(); if (d) return d;
  const job = App.panelJob(); if (S.open === '@job' && job) return job;
  const doing = job && App.busy() ? S.job.job.action : null, all = problems().filter(i => !doing || !i.action || i.action.id !== doing); if (!all.length) return job;
  /* While a job or its result is on screen, that comes first and there is no second big button. */
  if (job) return `${job}<section class="iss-list"><h3>${t('Còn lại', 'Still to do')}</h3>${flat(all)}</section>`;
  const first = all.find(i => rootOf(i) === i) || all[0], rest = all.filter(i => i !== first);
  return hero(first) + (rest.length ? `<section class="iss-list"><h3>${t(`Sau đó, ${rest.length} việc nữa`, `Then ${rest.length} more`)}</h3>${flat(rest)}</section>` : '');
};

/* ---------- opening and closing ---------- */
let focus = null;
App.focusNext = id => { focus = id; };
App.onRender(() => { if (!focus) return; const e = document.getElementById(focus); focus = null; if (e) { e.focus({ preventScroll: true }); if (e.id.startsWith('iss-') && e.id !== 'iss-h') e.scrollIntoView({ block: 'nearest' }); } });
App.on('issue', code => {
  const was = S.open || (current() || {}).code, i = code && App.issue(code);
  S.open = i ? i.code : null;
  if (S.view === 'home') S.sel = i ? i.part : null;
  App.focusNext(i ? 'iss-h' : 'iss-' + was);
  App.render(); App.$('#page').scrollTop = 0;
});
document.addEventListener('keydown', ev => { if (ev.key === 'Escape' && !App.$('#dlg').open && (S.open || (S.view === 'home' && S.sel))) App.actions.issue(''); });
})();
