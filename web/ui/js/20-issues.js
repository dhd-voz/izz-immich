/* Problems: the list in root-cause order, one problem in detail, and in plain words what each repair does.
   App.s.open holds the code of the problem being read, or "@job" while the running job is being read. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic;

/* What a button does and what it leaves alone. Shown before anything starts; keep it as true as docs/CONTRACT.md section 3. */
const DO = {
  'docker.start': () => [t('Bật lại Docker, phần mềm nền mà Immich cần để chạy.', 'Starts Docker again, the software Immich runs in.'), t('Ảnh và phiên bản Immich.', 'Photos and the Immich version.')],
  'immich.start': () => [t('Khởi động các dịch vụ đang thiếu, đúng phiên bản đang dùng.', 'Starts the missing services, on the version in use.'), t('Ảnh và phiên bản Immich. Không cập nhật gì.', 'Photos and the Immich version. Nothing is updated.')],
  'immich.repair': () => [t('Tạo lại các dịch vụ của Immich, đúng phiên bản đang dùng, và tải image còn thiếu. Nếu lần cập nhật trước còn dở thì dùng phiên bản của lần cập nhật đó, và database có thể được chuyển đổi, không quay lại được.', 'Recreates the Immich services, on the version in use, and downloads missing images. If an earlier update is unfinished, it uses the version of that update, and the database may be converted, which cannot be undone.'), t('Tệp ảnh gốc và bản sao lưu.', 'The original photo files and the backups.')],
  'disk.clean': () => [t('Xoá image Docker không dùng, rút nhật ký hệ thống còn khoảng 500 MB và xoá bộ đệm gói cài đặt (apt).', 'Removes unused Docker images, shortens the system logs to about 500 MB and empties the package cache (apt).'), t('Ảnh, video, database và bản sao lưu.', 'Photos, videos, the database and backups.')],
  'data.mount': () => [t('Dừng Immich, gắn đúng ổ chứa ảnh, rồi chạy lại.', 'Stops Immich, mounts the right photo disk, then starts again.'), t('Tệp trên ổ. Không định dạng, không di chuyển gì.', 'Files on the disk. Nothing is formatted or moved.')],
  'backup.run': () => [t('Chép database, ảnh mới và cấu hình sang ổ sao lưu. Xoá các bộ sao lưu quá hạn, luôn giữ những bộ tốt mới nhất.', 'Copies the database, new photos and settings to the backup disk. Deletes expired backup sets and always keeps the newest good ones.'), t('Ảnh gốc, chỉ đọc.', 'The original photos, which are only read.')],
  'backup.mount': () => [t('Tìm và gắn lại đúng ổ sao lưu đã đăng ký.', 'Finds and mounts the registered backup disk.'), t('Các ổ khác. Không định dạng ổ nào.', 'Other disks. Nothing is formatted.')],
  'backup.timer': () => [t('Bật lại lịch sao lưu mỗi đêm. Nếu đã lỡ một đêm, máy có thể sao lưu bù ngay.', 'Turns the nightly schedule back on. If a night was missed, a backup may start at once.'), t('Ảnh gốc, chỉ đọc.', 'The original photos, which are only read.')],
  'backup.setup': () => [t('Sao lưu mỗi đêm vào ổ đã chọn. Nếu đang dùng ổ sao lưu khác, ổ cũ thôi được dùng.', 'Backs up every night to the chosen disk. If another backup disk is in use now, it will no longer be used.'), t('Tệp đang có trên ổ mới và dữ liệu trên ổ cũ. Không định dạng ổ nào.', 'Files already on the new disk and the data on the old one. No disk is formatted.')],
  'backup.verify': () => [t('Đọc lại từng tệp sao lưu và so mã băm. Tệp hỏng trên ổ sao lưu chỉ được thay khi đã chứng minh ảnh gốc còn đúng, và tệp hỏng vẫn được giữ lại.', 'Reads every backup file again and compares hashes. A damaged file on the backup disk is replaced only when the original is proven right, and the damaged file is kept.'), t('Ảnh gốc và database đang dùng.', 'The original photos and the live database.')],
  'backup.restoretest': () => [t('Nạp bản sao mới nhất vào một database tạm, đếm ảnh, đối chiếu với tệp ảnh trên ổ sao lưu, rồi xoá database tạm. Cần chỗ trống tạm thời.', 'Loads the newest copy into a throw-away database, counts the photos, compares them with the photo files on the backup disk, then removes it. Needs free space for a while.'), t('Ảnh và database đang dùng.', 'The photos and the live database.')],
  'immich.update': () => [t('Sao lưu trước, rồi cập nhật Immich và đếm lại ảnh. Database có thể được chuyển đổi một chiều: muốn về bản cũ thì phải khôi phục bản sao lưu.', 'Backs up first, then updates Immich and counts the photos. The database may be converted one way: going back means restoring the backup.'), t('Tệp ảnh gốc.', 'The original photo files.')],
  'immich.setup': () => [t('Cài Docker và Immich, gắn ổ đã chọn và lưu ảnh ở đó.', 'Installs Docker and Immich, mounts the chosen disk and keeps the photos there.'), t('Dữ liệu đang có trên các ổ. Không định dạng ổ nào.', 'Data already on the disks. No disk is formatted.')],
  'tailscale.up': () => [t('Lấy liên kết để bạn đăng nhập Tailscale.', 'Gets a link for you to sign in to Tailscale.'), t('Ảnh, database và cổng ra Internet.', 'Photos, the database and internet ports.')],
  'tailscale.serve': () => [t('Tạo địa chỉ riêng có HTTPS cho Immich, chỉ thiết bị trong Tailscale của bạn mở được. Tên máy sẽ được ghi vào danh bạ chứng chỉ công khai, ai cũng xem được.', 'Creates a private HTTPS address for Immich that only your Tailscale devices can open. The machine name is written to the public certificate log, which anyone can read.'), t('Cổng ra Internet, vẫn đóng.', 'Internet ports, which stay closed.')],
  'tool.update': () => [t('Tải bản izz-immich mới, kiểm chữ ký rồi mới đổi. Trang này khởi động lại và mất kết nối vài giây.', 'Downloads the new izz-immich and checks its signature before switching. This page restarts and loses its connection for a few seconds.'), t('Immich, ảnh và database.', 'Immich, photos and the database.')],
};
App.does = id => (Object.hasOwn(DO, id) ? DO[id]() : ['', '']);

const level = i => i.severity === 'critical' ? ['crit', i.security ? t('Cần sửa, về bảo mật', 'Needs fixing, security') : t('Cần sửa', 'Needs fixing')]
  : i.severity === 'warning' ? ['warn', i.security ? t('Nên xem, về bảo mật', 'Worth a look, security') : t('Nên xem', 'Worth a look')]
  : ['info', /_UNKNOWN$/.test(i.code) ? t('Chưa đo được', 'Not measured') : t('Thông tin', 'For information')];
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

function row(i, dep) {
  const [c, word] = level(i), going = App.busy() && i.action && S.job.job.action === i.action.id;
  return `<button type="button" class="iss-row" id="iss-${esc(i.code)}" data-a="issue:${esc(i.code)}">${going ? ic('spin', 22, 'turn') : dot(c)}<span class="iss-tx"><b>${esc(T(i.title))}</b><span><em class="${c}">${going ? t('Đang sửa', 'Being fixed') : word}</em>${i.summary ? '. ' + esc(T(i.summary)) : ''}</span>${dep ? `<span class="wait">${t('Sửa mục phía trên trước', 'Fix the one above first')}</span>` : ''}</span>${ic('right', 18)}</button>`;
}
/* What a cause brings with it hangs under it on one line. */
App.issueRows = list => {
  const all = ordered(list), g = [];
  for (const i of all) { const r = rootOf(i), h = r !== i && g.find(x => x.root === r); if (h) h.deps.push(i); else g.push({ root: i, deps: [] }); }
  return `<ol class="iss">${g.map(x => `<li>${row(x.root)}${x.deps.length ? `<ol class="iss-deps">${x.deps.map(d => `<li>${row(d, true)}</li>`).join('')}</ol>` : ''}</li>`).join('')}</ol>`;
};

/* ---------- one problem ---------- */
function detail(i) {
  const [c, word] = level(i), root = rootOf(i), a = i.action, ev = i.evidence || [], [does, safe] = a ? App.does(a.id) : ['', ''];
  let act;
  if (root !== i) act = `<h3>${t('Sửa nguyên nhân trước', 'Fix the cause first')}</h3><p>${t('Mục này do một mục khác gây ra. Sửa riêng nó lúc này sẽ hỏng lại.', 'Another problem causes this one. Fixing it alone now would not last.')}</p><button type="button" class="btn" id="iss-root" data-a="issue:${esc(root.code)}">${esc(T(root.title))}${ic('right', 18)}</button>`;
  else if (a && App.busy()) act = `<p>${t('Đang có việc khác chạy. Sửa được mục này khi việc đó xong.', 'Another operation is running. This can be fixed when it has finished.')}</p><button type="button" class="btn line" id="iss-job" data-a="job-open">${t('Xem việc đang chạy', 'See the running job')}</button>`;
  else if (a) act = `${does ? `<dl class="does"><dt>${t('Nút này sẽ', 'This button')}</dt><dd>${does}</dd><dt>${t('Không động tới', 'Not touched')}</dt><dd>${safe}</dd></dl>` : ''}${App.startBtn({ id: 'fix-' + i.code, act: a.id, args: a.args, label: T(a.label), kind: i.severity === 'critical' ? 'fix' : '' })}${a.risk && a.risk !== 'low' ? `<p class="small dim">${t('Bạn sẽ được xem trước rồi mới xác nhận.', 'You see the details before you confirm.')}</p>` : ''}`;
  else {
    const g = i.guide || { text: { vi: 'Trang này chưa sửa được mục này. Mở terminal của máy chủ, chạy lệnh dưới và chọn Kiểm tra tình trạng máy.', en: 'This page cannot fix this. Open a terminal on the server, run the command below and choose Check machine health.' }, command: 'sudo izz-immich' };
    act = `<h3>${t('Cách sửa', 'How to fix it')}</h3><p>${esc(T(g.text))}</p>${g.command ? App.cmd(g.command, 'iss-copy') + `<p class="small dim">${t('Dán vào terminal của máy chủ rồi bấm Enter.', 'Paste it into a terminal on the server, then press Enter.')}</p>` : ''}`;
  }
  return `<article class="iss-d"><button type="button" class="tback" id="iss-back" data-a="issue:">${ic('left', 18)}${S.view === 'home' ? t('Tất cả vấn đề', 'All problems') : t('Quay lại', 'Back')}</button>
<p class="lv">${dot(c)}<em class="${c}">${word}</em></p><h2 id="iss-h" tabindex="-1">${esc(T(i.title))}</h2>${i.summary ? `<p class="dim">${esc(T(i.summary))}</p>` : ''}
${T(i.why) ? `<h3>${t('Vì sao', 'Why')}</h3><p>${esc(T(i.why))}</p>` : ''}
${ev.length ? `<h3>${t('Máy đo được', 'Measured')}</h3><dl class="meas">${ev.map(e => `<div><dt>${esc(T(e.label))}</dt><dd>${esc(e.value ?? t('không rõ', 'unknown'))}</dd></div>`).join('')}</dl>` : ''}
<div class="iss-act">${act}</div>${S.tech && i.tech ? `<h3>${t('Dữ liệu thô', 'Raw data')}</h3><pre tabindex="0">${esc(i.tech)}</pre>` : ''}</article>`;
}
/* The problem being read: opened from the list, or the only one of the part selected in the scene. */
function current() {
  const i = S.open && App.issue(S.open); if (i) return i;
  if (S.view !== 'home' || !S.sel || S.open || App.busy()) return null;
  const l = problems().filter(x => x.part === S.sel); return l.length === 1 ? l[0] : null;
}
App.issueDetail = () => { const i = current(); return i ? detail(i) : ''; };

App.panelIssues = () => {
  const d = App.issueDetail(); if (d) return d;
  const job = App.panelJob(); if (S.open === '@job' && job) return job;
  const all = problems(), here = S.view === 'home' && S.sel ? all.filter(i => i.part === S.sel) : [], list = here.length ? here : all;
  if (!list.length) return job;
  const n = list.filter(i => i.severity === 'critical').length, w = list.length - n;
  const count = [n && t(`${n} mục cần sửa`, `${n} to fix`), w && t(`${w} mục nên xem`, `${w} worth a look`)].filter(Boolean).join(', ');
  return `${job}<section class="iss-list"><h2>${list.length > 1 && n ? t('Sửa lần lượt từ trên xuống', 'Fix them from the top down') : n ? t('Một việc cần sửa', 'One thing to fix') : t('Nên xem', 'Worth a look')}</h2>${list.length > 1 ? `<p class="dim">${count}.</p>` : ''}${App.issueRows(list)}</section>`;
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
