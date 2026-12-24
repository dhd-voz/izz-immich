/* Backup page. Restoring is never started here: the page only hands over the commands. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc;
const B = { pick: null, change: false, how: false, all: false };
const FS = ['ext4', 'xfs', 'btrfs'];                           // what the backup script can use
const num = x => x != null && Number.isFinite(+x);
const when = e => { const d = new Date(e * 1000), n = new Date(); n.setDate(n.getDate() + 1); return `${App.clock(e)} ${d.toDateString() === n.toDateString() ? t('ngày mai', 'tomorrow') : App.date(e)}`; };
const facts = rows => `<dl class="meas">${rows.filter(Boolean).map(([k, v]) => `<div><dt>${k}</dt><dd>${v == null || v === '' ? t('không rõ', 'unknown') : esc(v)}</dd></div>`).join('')}</dl>`;

/* ---------- choosing a disk ---------- */
const reason = d => d.use === 'system' ? t('Đang chứa hệ điều hành. Bản sao phải nằm trên ổ khác.', 'This disk runs the operating system. Backups need a different disk.')
  : d.use === 'data' ? t('Đang chứa ảnh gốc. Bản sao phải nằm trên ổ khác.', 'This disk holds your original photos. Backups need a different disk.')
  : !d.fstype ? t('Ổ chưa có định dạng.', 'This disk isn\'t formatted.')
  : !FS.includes(d.fstype) ? t(`Định dạng ${d.fstype} chưa dùng được. Cần ext4, xfs hoặc btrfs.`, `This disk uses ${d.fstype}. It needs to be ext4, xfs or btrfs.`)
  : t('Công cụ không cho dùng ổ này. Có thể nó nằm chung ổ vật lý với hệ thống hoặc ảnh.', 'This disk can\'t be used. It may be part of the same physical disk as the system or your photos.');
function picker() {
  const all = S.status.disks;
  const scan = `<button type="button" class="btn line" id="bk-scan" data-a="bk-scan">${t('Tìm lại ổ', 'Scan for disks')}</button>`;
  if (!Array.isArray(all)) return `<h3>${t('Chưa đọc được danh sách ổ', 'Couldn\'t read the list of disks')}</h3><p class="dim">${t('Máy tự đo lại mỗi 30 giây. Nếu vẫn vậy, chạy lệnh dưới trong terminal và chọn Sao lưu ngay.', 'The server checks every 30 seconds. If this doesn\'t go away, run the command below in a terminal and choose Back up now.')}</p>${App.cmd('sudo izz-immich', 'bk-c0')}<div class="acts">${scan}</div>`;
  const good = d => (d.ok_for || []).includes('backup') && d.uuid && !['system', 'data'].includes(d.use), ok = all.filter(good), no = all.filter(d => !good(d)), m = S.status.metrics || {}, used = num(m.disk_total_gb) && num(m.disk_free_gb) ? m.disk_total_gb - m.disk_free_gb : null;
  if (B.pick && !ok.some(d => d.uuid === B.pick)) B.pick = null;
  const name = d => esc(d.label || d.uuid), size = d => `${App.gb(d.size_gb)}, ${t('trống', 'free')} ${App.gb(d.free_gb)}`;
  const chosen = ok.find(d => d.uuid === B.pick) || (ok.length === 1 ? ok[0] : null);
  return `${ok.length ? `<fieldset class="disks"><legend>${t('Chọn ổ giữ bản sao', 'Choose a backup disk')}</legend>${ok.map((d, i) => `<label for="bk-d-${i}"><input type="radio" name="bk-disk" id="bk-d-${i}" value="${esc(d.uuid)}" ${chosen === d ? 'checked' : ''}><span><b>${name(d)}</b><span>${size(d)}${d.use === 'backup' ? t(', đang dùng để sao lưu', ', current backup disk') : ''}</span>${num(used) && num(d.free_gb) && d.free_gb < used && d.use !== 'backup' ? `<span class="amber">${t(`Có thể không đủ chỗ: ổ chính đang dùng ${App.gb(used)}.`, `May be too small: ${App.gb(used)} is used on the main disk.`)}</span>` : ''}</span></label>`).join('')}</fieldset>
<p class="small dim">${t('Không định dạng ổ. Tệp đang có trên ổ được giữ nguyên.', 'The disk won\'t be formatted. Files already on it are kept.')}</p><p id="bk-err" class="plan-err" role="alert"></p><div class="acts"><button type="button" class="btn" id="bk-setup" data-a="bk-setup" ${App.starting === 'bk-setup' ? 'aria-busy="true"' : ''}>${chosen ? t('Sao lưu mỗi đêm vào ', 'Back up every night to ') + name(chosen) : t('Bật sao lưu mỗi đêm', 'Turn on nightly backup')}</button>${scan}</div>`
  : `<h3>${t('Chưa có ổ nào dùng được', 'No suitable disk yet')}</h3><ol class="todo"><li><b>${t('Cắm một ổ rời vào máy chủ', 'Plug an external disk into the server')}</b><span>${num(used) ? t(`Chọn ổ còn trống hơn ${App.gb(used)}, bằng phần đang dùng trên ổ chính.`, `It needs more than ${App.gb(used)} of free space, as much as the main disk uses now.`) : t('Chọn ổ lớn hơn phần ảnh đang có.', 'It should be big enough for all your photos.')}</span></li>
<li><b>${t('Ổ cần định dạng ext4, xfs hoặc btrfs', 'The disk must be formatted as ext4, xfs or btrfs')}</b><span>${t('Trang này không định dạng ổ, vì việc đó xoá sạch mọi tệp trên ổ. Dùng ứng dụng Disks của Ubuntu. Máy chủ không có màn hình thì định dạng trên một máy Ubuntu khác rồi mang về.', 'This page never formats disks, because that erases everything on them. Use the Disks app in Ubuntu. If the server has no screen, format the disk on another Ubuntu computer.')}</span></li>
<li><b>${t('Bấm Tìm lại ổ', 'Press Scan for disks')}</b><span>${t(`Máy quét ổ mỗi 30 giây, lần cuối lúc ${App.clock(S.status.measured_at)}.`, `The server scans every 30 seconds, last at ${App.clock(S.status.measured_at)}.`)}</span></li></ol><div class="acts">${scan}</div>`}
${no.length ? `<h3>${t('Ổ không dùng để sao lưu được', 'Disks that can\'t be used')}</h3><ul class="plain">${no.map(d => `<li><b>${name(d)}</b><span>${reason(d)}</span></li>`).join('')}</ul>` : ''}`;
}
document.addEventListener('change', e => { if (e.target.name === 'bk-disk') { B.pick = e.target.value; App.render(); } });
App.on('bk-setup', () => {
  const c = document.querySelector('input[name=bk-disk]:checked');
  if (!c) { App.$('#bk-err').textContent = t('Chọn một ổ ở trên trước.', 'Choose a disk first.'); return; }
  B.pick = c.value; App.start('backup.setup', { disk: c.value }, 'bk-setup');
});
App.on('bk-scan', async () => {
  try { await App.data.refresh(); } catch { App.toast(t('Chưa nối được tới máy chủ.', 'Can\'t reach the server.')); return; }
  App.toast(t(`Danh sách ổ đo lúc ${App.clock(S.status && S.status.measured_at)}. Vừa cắm ổ thì chờ 30 giây.`, `Disks as of ${App.clock(S.status && S.status.measured_at)}. If you just plugged one in, wait 30 seconds.`));
});
App.on('bk-change', () => { B.change = !B.change; App.render(); });
App.on('bk-how', () => { B.how = !B.how; App.render(); });
App.on('bk-all', () => { B.all = !B.all; App.render(); });

/* ---------- parts of the page ---------- */
const STATE = { ok: () => t('Đủ', 'Complete'), partial: () => t('Thiếu', 'Incomplete'), failed: () => t('Hỏng', 'Failed') };
function sets(b) {
  const l = [...(b.sets || [])].sort((x, y) => y.at - x.at), show = B.all ? l : l.slice(0, 5);
  if (!l.length) return `<section><h3>${t('Các bộ sao lưu', 'Backups')}</h3><p class="dim">${b.sets ? t('Chưa có bộ nào.', 'None yet.') : t('Chưa đọc được danh sách.', 'Couldn\'t read the list.')}</p></section>`;
  return `<section><h3>${t('Các bộ sao lưu', 'Backups')}</h3><table class="sets"><thead class="sr"><tr><th>${t('Lúc', 'Time')}</th><th>${t('Ảnh', 'Photos')}</th><th>${t('Tình trạng', 'State')}</th></tr></thead><tbody>${show.map(x => `<tr><th scope="row"><b>${esc(when(x.at))}</b><span>Immich ${esc(x.version || t('không rõ bản', 'unknown version'))}</span></th><td>${num(x.assets) ? App.num(x.assets) + t(' ảnh', ' photos') : t('không rõ số ảnh', 'photo count unknown')}</td><td class="s-${esc(x.state)}">${STATE[x.state] ? STATE[x.state]() : t('Không rõ', 'Unknown')}</td></tr>`).join('')}</tbody></table>${l.length > 5 ? `<button type="button" class="btn line" id="bk-all" data-a="bk-all">${B.all ? t('Thu gọn', 'Show fewer') : t(`Xem cả ${l.length} bộ`, `Show all ${l.length}`)}</button>` : ''}</section>`;
}
const tests = () => `<section><h3>${t('Thử xem bản sao có dùng được không', 'Make sure your backup works')}</h3><ul class="tests">
<li><div><b>${t('Khôi phục thử', 'Test restore')}</b><span>${App.does('backup.restoretest')[0]}</span></div>${App.startBtn({ id: 'bk-test', act: 'backup.restoretest', label: t('Khôi phục thử', 'Test restore'), kind: 'line' })}</li>
<li><div><b>${t('Kiểm tra bộ sao lưu', 'Verify the backup')}</b><span>${App.does('backup.verify')[0]} ${t('Nhiều ảnh thì có thể mất vài giờ.', 'This can take hours if you have a lot of photos.')}</span></div>${App.startBtn({ id: 'bk-verify', act: 'backup.verify', label: t('Kiểm tra', 'Verify'), kind: 'line' })}</li></ul></section>`;
function restore(b) {
  const l = (b.sets || []).filter(x => x.state === 'ok').sort((x, y) => y.at - x.at)[0];
  return `<section><h3>${t('Khi cần lấy lại ảnh', 'Getting your photos back')}</h3><p class="dim">${t('Khôi phục thay cả database đang dùng, nên chỉ làm trong terminal, nơi công cụ hỏi lại từng bước.', 'Restoring replaces the live database, so it\'s only done in a terminal, where the tool confirms every step.')}</p>
<button type="button" class="btn line" id="bk-how" data-a="bk-how" aria-expanded="${B.how}">${B.how ? t('Ẩn cách khôi phục', 'Hide steps') : t('Xem cách khôi phục', 'See how to restore')}</button>${B.how ? `<ol class="todo">
<li><b>${t('Mở terminal của máy chủ, giữ cho việc sống khi rớt mạng', 'Start a session that survives a dropped connection')}</b>${App.cmd('tmux new -s izz', 'bk-c1')}<span>${t('Chưa có tmux thì cài trước:', 'If tmux isn\'t installed, install it first:')}</span>${App.cmd('sudo apt install tmux', 'bk-c2')}</li>
<li><b>${t('Mở công cụ', 'Open the tool')}</b>${App.cmd('sudo izz-immich', 'bk-c3')}</li>
<li><b>${t('Chọn lần lượt', 'Choose these menu items in order')}</b><span>${t('Chuyển sang chế độ nâng cao, Sao lưu & khôi phục, Khôi phục từ một bộ sao lưu.', 'Switch to advanced mode, Backup & restore, Restore from a backup set.')}</span></li>
<li><b>${t('Chọn bộ theo ngày giờ', 'Pick a backup by date and time')}</b><span>${l ? t(`Bộ đủ gần nhất: ${when(l.at)}.`, `Latest complete backup: ${when(l.at)}.`) : t('Chưa thấy bộ nào đủ.', 'No complete backup was found.')} ${t('Ảnh thêm sau lúc đó có thể không hiện trong Immich.', 'Photos added after that may not show up in Immich.')}</span></li></ol>` : ''}</section>`;
}

App.view('backup', {
  title: () => t('Sao lưu', 'Backup'), part: 'backup',
  render() {
    const d = App.issueDetail(); if (d) return d;
    const job = App.panelJob(), head = (h, p, body = '') => `<div class="pg">${job}<section><h2 class="pg-h">${h}</h2>${p ? `<p class="dim">${p}</p>` : ''}${body}</section>`;
    const s = S.status, b = s && s.backup;
    if (!s || S.offline || S.stale || !b || b.enabled == null) return head(t('Không rõ tình trạng sao lưu', 'Backup status unknown'), b && b.last_ok_at ? t(`Theo số đo lúc ${App.clock(s.measured_at)}, bản tốt gần nhất là ${esc(when(b.last_ok_at))}.`, `As of ${App.clock(s.measured_at)}, the last good backup was made at ${esc(when(b.last_ok_at))}.`) : t('Máy chưa đo được phần này.', 'The server couldn\'t check this.'), `<div class="acts"><button type="button" class="btn line" id="bk-again" data-a="refresh">${t('Kiểm tra lại', 'Check again')}</button></div>`) + (s && b && b.enabled ? restore(b) : '') + '</div>';
    if (s.installed === false) return head(t('Chưa cài Immich', 'Immich isn\'t installed'), t('Cài xong mới có ảnh để sao lưu.', 'There is nothing to back up yet.'), `<div class="acts"><button type="button" class="btn" id="bk-in" data-a="go:setup">${t('Cài Immich', 'Install Immich')}</button></div>`) + '</div>';
    if (!b.enabled) return head(t('Ảnh chưa có bản sao lưu', 'Your photos aren\'t backed up'), t('Nếu ổ chính hỏng, ảnh sẽ mất. Cần một ổ thứ hai để giữ bản sao mỗi đêm.', 'If the main disk fails, you lose your photos. A second disk can keep a copy, updated every night.'), picker()) + '</div>';
    const iss = App.problems().filter(i => i.part === 'backup'), last = (b.sets || []).filter(x => x.state === 'ok').sort((x, y) => y.at - x.at)[0], im = s.immich || {}, m = s.metrics || {};
    const old = b.last_ok_at && s.measured_at - b.last_ok_at > 48 * 3600, more = last && num(last.assets) && num(im.assets) ? im.assets - last.assets : null;
    const title = iss.length ? esc(T(iss[0].title)) : !b.last_ok_at ? t('Chưa có bản sao lưu nào xong', 'No backup completed yet') : old ? t('Bản sao lưu đã cũ', 'Your backup is out of date') : t(`Đã sao lưu lúc ${esc(when(b.last_ok_at))}`, `Backed up at ${esc(when(b.last_ok_at))}`);
    const run = App.busy() ? '' : App.startBtn({ id: 'bk-run', act: 'backup.run', label: t('Sao lưu ngay', 'Back up now'), kind: iss.length ? 'line' : '' });
    return head(title, iss.length ? '' : more > 0 ? t(`Có ${App.num(more)} ảnh và video mới chưa sao lưu.`, `${more === 1 ? '1 new photo or video isn’t' : App.num(more) + ' new photos and videos aren’t'} backed up yet.`) : last && num(last.assets) ? t(`Bộ gần nhất có ${App.num(last.assets)} ảnh và video.`, `The latest backup has ${App.num(last.assets)} photos and videos.`) : '',
      `${iss.length ? App.issueRows(iss, iss.length > 1) : ''}${facts([[t('Bản tốt gần nhất', 'Last good backup'), b.last_ok_at ? when(b.last_ok_at) : t('chưa có', 'none yet')], [t('Lần tới', 'Next backup'), b.next_at && when(b.next_at)], [t('Ổ sao lưu', 'Backup disk'), b.disk_label], [t('Ổ còn trống', 'Free space'), num(m.backup_free_gb) ? App.gb(m.backup_free_gb) : '']])}<div class="acts">${run}</div>`)
      + (App.nightsHTML ? App.nightsHTML() : '') + tests() + sets(b) + restore(b) + `<section><h3>${t('Dùng ổ khác để sao lưu', 'Use a different backup disk')}</h3><button type="button" class="btn line" id="bk-change" data-a="bk-change" aria-expanded="${B.change}">${B.change ? t('Giữ ổ hiện tại', 'Keep this disk') : t('Chọn ổ khác', 'Choose a different disk')}</button>${B.change ? picker() : ''}</section></div>`;
  },
});
})();
