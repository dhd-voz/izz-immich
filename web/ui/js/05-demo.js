/* Sample data for the mockup. Same interface as 06-live.js; runs no command.
   ?s=ok|patch|warn|bad|update|updatefail|offline|setup|pair   ?speed=10 */
(() => {
'use strict';
const App = window.App, S = App.s, t2 = (vi, en) => ({ vi, en });
const SPEED = +App.query.get('speed') || 1, H = 3600, D = 86400;
const now = () => Math.floor(Date.now() / 1000);
const at = (daysAgo, h, m = 0) => { const d = new Date(); d.setDate(d.getDate() - daysAgo); d.setHours(h, m, 0, 0); return Math.floor(d / 1000); };
const SC = [['ok', t2('Mọi thứ ổn', 'All good')], ['patch', t2('Có bản vá bảo mật', 'Security fix waiting')], ['warn', t2('Sao lưu hỏng, Immich vẫn chạy', 'Backup failed, Immich runs')], ['bad', t2('Có 3 lỗi, bấm sửa', '3 problems to fix')],
  ['update', t2('Đang cập nhật', 'Updating')], ['updatefail', t2('Cập nhật thất bại', 'Update failed')], ['offline', t2('Mất kết nối', 'Connection lost')], ['setup', t2('Cài lần đầu', 'First installation')], ['pair', t2('Ghép thiết bị mới', 'Pair a new device')]];
let sc, W, timer = null, plans = {};

/* ---------- the pretend machine ---------- */
function reset(name) {
  clearInterval(timer); timer = null; plans = {};
  sc = name;
  const old = ['patch', 'update', 'updatefail'].includes(sc);
  W = { installed: sc !== 'setup', free: sc === 'bad' ? 1.2 : 214, immich: sc !== 'bad', backup: !['bad', 'warn', 'setup'].includes(sc), backupOn: sc !== 'setup', ver: old ? 'v3.3.5' : 'v3.4.3', cleaned: false, tries: 0, remote: sc !== 'setup', patched: false, pin: sc !== 'pair' && sc !== 'setup', admin: sc !== 'setup', updateFailed: false };
  S.offline = false; S.stale = false; S.job = null; S.sel = null; S.open = null;
  S.session = sc === 'pair' ? { paired: false } : { paired: true, csrf: 'demo', device: { id: 'd1', name: App.t('Máy tính của Dat', "Dat's laptop") }, pin_set: W.pin };
  S.activity = sc === 'setup' ? [] : [
    { at: at(0, 3, 21), device: App.t('Lịch tự động', 'Schedule'), title: ['bad', 'warn'].includes(sc) ? t2('Sao lưu hằng đêm', 'Nightly backup') : t2('Sao lưu hằng đêm', 'Nightly backup'), state: ['bad', 'warn'].includes(sc) ? 'failed' : 'succeeded' },
    { at: at(4, 20, 14), device: App.t('Máy tính của Dat', "Dat's laptop"), title: t2('Khôi phục thử bản sao lưu', 'Test restore of the backup'), state: 'succeeded' },
    { at: at(9, 9, 30), device: App.t('Điện thoại của Dat', "Dat's phone"), title: t2('Dọn 6,1 GB image Docker cũ', 'Cleared 6.1 GB of old Docker images'), state: 'succeeded' }];
  S.history = history(); measure();
  if (sc === 'offline') { S.offline = true; S.age = 14 * 60 + 8; S.status.measured_at -= S.age; }
  if (sc === 'update' || sc === 'updatefail') { play('immich.update', { version: 'v3.4.3' }, 2); }
}
function history() {
  const n = 30, disk = [], nights = [], cpu = [];
  for (let i = 0; i < n; i++) {
    const day = n - 1 - i, v = sc === 'bad' ? 62 - i * 1.55 - (i > 20 ? (i - 20) * 1.72 : 0) : 240 - i * 0.9 + (i % 5) * 0.5;
    disk.push([at(day, 12), +(i === n - 1 ? W.free : Math.max(1.2, v)).toFixed(1)]);
    const d = new Date(at(day, 12) * 1000), iso = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
    nights.push({ date: iso, state: ['bad', 'warn'].includes(sc) && day < 2 && !(W.backup && day === 0) ? 'failed' : day === 17 ? 'partial' : 'ok' });
    cpu.push([at(day, 12), 6 + (i * 7) % 11]);
  }
  return sc === 'setup' ? { disk: [], nights: [], cpu: [] } : { disk, nights, cpu };
}
const sets = () => !W.backupOn ? [] : (W.backup ? [0, 1, 2, 3] : [2, 3, 4]).map(d => { const e = at(d, 3, 17), x = new Date(e * 1000); return { id: `${x.getFullYear()}${String(x.getMonth() + 1).padStart(2, '0')}${String(x.getDate()).padStart(2, '0')}-031700`, at: e, version: d > 1 ? 'v3.3.5' : W.ver, assets: 48212 - d * 42, state: 'ok' }; });

/* ---------- problems ---------- */
const ISS = {
  DISK_FULL: () => ({ code: 'DISK_FULL', severity: 'critical', part: 'disk', title: t2(`Ổ chính chỉ còn ${App.num(W.free, 1)} GB`, `Main disk has only ${W.free} GB left`), summary: t2('Nguyên nhân gốc. Sửa mục này trước.', 'The root cause. Fix this first.'),
    why: t2('Image Docker cũ sau các lần cập nhật và nhật ký hệ thống đã chiếm 23,7 GB. Khi hết chỗ, database của Immich tự dừng để tránh ghi hỏng.', 'Old Docker images and system logs took 23.7 GB. With no space left, the Immich database stops itself to avoid damaged writes.'),
    evidence: [{ label: t2('Còn trống', 'Free'), value: '1,2 / 480 GB' }, { label: t2('Cần ít nhất', 'Needed'), value: '20 GB' }, { label: t2('Dọn được an toàn', 'Safe to clear'), value: '23,7 GB' }],
    blocked_by: [], action: { id: 'disk.clean', args: { items: 'images,journal,apt' }, label: t2('Dọn 23,7 GB', 'Clear 23.7 GB'), risk: 'medium' }, guide: null, security: false, tech: '/dev/nvme0n1p2  ext4  480G  /\npostgres: could not write to file "pg_wal/xlogtemp.31": No space left on device' }),
  IMMICH_DOWN: b => ({ code: 'IMMICH_DOWN', severity: 'critical', part: 'immich', title: t2('Immich không phản hồi', 'Immich is not responding'), summary: b ? t2('Do ổ chính đầy.', 'Caused by the full disk.') : t2('Đã có chỗ trống, khởi động lại được rồi.', 'There is room again, so it can start.'),
    why: t2('Database dừng vì hết chỗ nên Immich dừng theo. Nếu Immich hiện trang tạo tài khoản quản trị, đừng tạo: trang đó hiện ra khi chưa nối được database, không có nghĩa là mất ảnh.', 'The database stopped for lack of space and Immich stopped with it. If Immich shows a page to create an admin account, do not create one: it appears when the database cannot be reached and does not mean photos are gone.'),
    evidence: [{ label: t2('Dịch vụ đang chạy', 'Services running'), value: '2 / 4' }, { label: t2('Tệp ảnh đếm được trên ổ', 'Photo files counted on disk'), value: '48.212' }, { label: t2('Trả lời', 'Answer'), value: 'connection refused' }],
    blocked_by: b ? ['DISK_FULL'] : [], action: { id: 'immich.start', args: {}, label: t2('Khởi động lại Immich', 'Restart Immich'), risk: 'low' }, guide: null, security: false, tech: 'immich_server    Restarting (1) 12 seconds ago\nimmich_postgres  Restarting (1) 9 seconds ago\nGET 127.0.0.1:2283/api/server/ping -> connection refused' }),
  BACKUP_DISK_OFFLINE: b => ({ code: 'BACKUP_DISK_OFFLINE', severity: 'warning', part: 'backup', title: t2('Sao lưu hỏng 2 đêm liền', 'Backup failed 2 nights in a row'), summary: t2('Ảnh thêm trong 2 ngày qua mới có một bản.', 'Photos from the last 2 days exist only once.'),
    why: t2('Máy không thấy ổ sao lưu. Thường do lỏng dây USB hoặc ổ mất nguồn. Kiểm tra dây rồi bấm nút.', 'The server cannot see the backup disk. Usually a loose USB cable or a disk without power. Check the cable, then press the button.'),
    evidence: [{ label: t2('Ổ đã đăng ký', 'Registered disk'), value: 'Elements 4 TB' }, { label: t2('Bản tốt gần nhất', 'Last good set'), value: App.clock(at(2, 3, 17)) + ', ' + App.date(at(2, 3, 17)) }],
    blocked_by: b ? ['IMMICH_DOWN'] : [], action: { id: 'backup.mount', args: {}, label: t2('Gắn lại ổ và sao lưu', 'Reconnect the disk and back up'), risk: 'low' }, guide: null, security: false, tech: 'izz-immich-backup.service: Failed with result \'exit-code\'\nexpected UUID=7c1e-a90f at /mnt/immich-backup, found: none' }),
  UPDATE_SECURITY: () => ({ code: 'UPDATE_SECURITY', severity: 'warning', part: 'immich', title: t2('Immich thiếu bản vá bảo mật', 'Immich lacks a security fix'), summary: t2('Nên cập nhật hôm nay.', 'Update today.'),
    why: t2('Bản v3.3.5 có lỗi cho phép chạy mã lạ qua một tệp được tải lên. Bản v3.4.3 đã vá.', 'Version v3.3.5 has a flaw that lets an uploaded file run foreign code. Version v3.4.3 fixes it.'),
    evidence: [{ label: t2('Đang chạy', 'Running'), value: 'v3.3.5' }, { label: t2('Đã vá từ', 'Fixed in'), value: 'v3.4.3' }], blocked_by: [], action: { id: 'immich.update', args: { version: 'v3.4.3' }, label: t2('Cập nhật lên v3.4.3', 'Update to v3.4.3'), risk: 'high' }, guide: null, security: true, tech: 'https://github.com/immich-app/immich/releases/tag/v3.4.3' }),
  UPDATE_UNVERIFIED: () => ({ code: 'UPDATE_UNVERIFIED', severity: 'critical', part: 'immich', title: t2('Cập nhật chưa xác minh được', 'The update is not verified'), summary: t2('Immich v3.4.3 đã khởi động nhưng chưa trả lời.', 'Immich v3.4.3 started but does not answer.'),
    why: t2('Database có thể đã chuyển sang bản mới, nên không được quay về bản cũ bằng cách đổi phiên bản. Hãy để công cụ sửa trên bản mới. Nếu vẫn hỏng, khôi phục bộ sao lưu làm ngay trước khi cập nhật.', 'The database may already be converted, so do not switch the version back. Let the tool repair the new version. If that fails, restore the backup made right before the update.'),
    evidence: [{ label: t2('Đang ghim', 'Pinned'), value: 'v3.4.3' }, { label: t2('Bản sao lưu trước cập nhật', 'Backup before the update'), value: App.clock(now() - 900) }], blocked_by: [], action: { id: 'immich.repair', args: {}, label: t2('Sửa trên bản v3.4.3', 'Repair on v3.4.3'), risk: 'medium' }, guide: null, security: false, tech: 'immich_server  Up 3 minutes (health: starting)\nGET /api/server/ping -> 502' }),
  BACKUP_OFF: () => ({ code: 'BACKUP_OFF', severity: 'warning', part: 'backup', title: t2('Chưa bật sao lưu', 'Backup is off'), summary: t2('Hỏng ổ chính là mất ảnh.', 'If the main disk fails, the photos are gone.'), why: t2('Ảnh mới có một bản duy nhất trên ổ chính. Cần một ổ khác để giữ bản thứ hai.', 'The photos exist once, on the main disk. A second disk is needed for the second copy.'), evidence: [{ label: t2('Ổ dùng được', 'Usable disk'), value: 'Elements 4 TB' }], blocked_by: [], action: { id: 'backup.setup', args: { disk: '7c1e-a90f' }, label: t2('Bật sao lưu hằng đêm', 'Turn on nightly backup'), risk: 'medium' }, guide: null, security: false, tech: '' }),
};
function measure() {
  if (S.offline) return;
  const full = W.free < 5, iss = [], n = now();
  if (W.installed) {
    if (full) iss.push(ISS.DISK_FULL());
    if (!W.immich) iss.push(W.updateFailed ? ISS.UPDATE_UNVERIFIED() : ISS.IMMICH_DOWN(full));
    if (!W.backupOn) iss.push(ISS.BACKUP_OFF()); else if (!W.backup) iss.push(ISS.BACKUP_DISK_OFFLINE(!W.immich));
    if (W.ver === 'v3.3.5' && W.immich) iss.push(ISS.UPDATE_SECURITY());
  }
  const st = (state, vi, en) => ({ state, fact: t2(vi, en) }), up = App.busy() && S.job.job.action === 'immich.update';
  S.status = { schema: 1, measured_at: n, tool_version: '4.0.0', installed: W.installed, overall: iss.some(i => i.severity === 'critical') ? 'bad' : iss.length ? 'warn' : 'ok',
    host: { name: 'photos', os: 'Ubuntu 24.04', cpus: 8, ram_gb: 32, uptime_s: 23 * D },
    parts: { phone: !W.installed || !W.admin ? st('off', 'chưa nối', 'not linked') : st('ok', '2 máy nối', '2 linked'), net: W.remote ? st('ok', 'đã nối', 'connected') : st('off', 'chưa bật', 'off'),
      immich: !W.installed ? st('off', 'chưa cài', 'not installed') : up ? st('ok', 'đang cập nhật', 'updating') : W.immich ? st(W.ver === 'v3.3.5' ? 'warn' : 'ok', W.ver, W.ver) : st('bad', 'đã dừng', 'stopped'),
      disk: st(full ? 'bad' : W.free < 20 ? 'warn' : 'ok', `còn ${App.num(W.free, W.free < 100 ? 1 : 0)} GB`, `${W.free} GB free`), backup: !W.backupOn ? st('off', 'chưa bật', 'off') : W.backup ? st('ok', 'còn mới', 'recent') : st('warn', 'hỏng 2 đêm', 'failed twice') },
    metrics: { cpu_pct: App.busy() ? 46 : 7, ram_used_gb: 5.1, ram_total_gb: 32, temp_c: 48, disk_free_gb: W.free, disk_total_gb: 480, backup_free_gb: W.backup ? 2900 : null },
    immich: { version: W.installed ? W.ver : null, assets: W.immich && W.installed ? (W.admin ? 48212 : 0) : null, running: W.immich ? 4 : 2, required: 4, port: 2283 },
    backup: { enabled: W.backupOn, last_ok_at: sets()[0] ? sets()[0].at : null, next_at: W.backupOn ? at(-1, 3, 17) : null, disk_label: 'Elements 4 TB', sets: sets() },
    updates: [{ id: 'immich', current: W.ver, available: W.ver === 'v3.3.5' ? 'v3.4.3' : null, security: true, action: 'immich.update' }, { id: 'ubuntu', current: '24.04', available: sc === 'patch' ? App.t('4 bản vá', '4 patches') : null, security: true, action: null }, { id: 'docker', current: '29.10.2', available: null, security: false, action: null }, { id: 'tailscale', current: '1.104.4', available: null, security: false, action: null }, { id: 'tool', current: '4.0.0', available: null, security: false, action: 'tool.update' }],
    issues: iss, links: W.installed ? [{ id: 'immich', url: 'https://photos.vi-du.ts.net' }, { id: 'tailscale', url: 'https://login.tailscale.com/admin/machines' }, { id: 'beszel', url: 'https://photos.vi-du.ts.net:8443' }, { id: 'dockhand', url: 'https://photos.vi-du.ts.net:9443' }] : [],
    disks: [{ uuid: 'aaaa-0001', label: 'NVMe 480 GB', size_gb: 480, free_gb: W.free, fstype: 'ext4', use: 'system', ok_for: ['data'] }, { uuid: 'bbbb-0002', label: 'SSD 4 TB', size_gb: 4000, free_gb: 3900, fstype: 'ext4', use: 'free', ok_for: ['data', 'backup'] }, { uuid: '7c1e-a90f', label: 'Elements 4 TB (USB)', size_gb: 4000, free_gb: 2900, fstype: 'ext4', use: W.backupOn ? 'backup' : 'free', ok_for: ['backup'] }], pending: null };
  S.age = 0; S.stale = false;
}

/* ---------- actions ---------- */
const st = (id, vi, en, cvi, cen, ms = 1800, x = {}) => ({ id, title: t2(vi, en), check: t2(cvi, cen), ms, ...x });
const JOBS = {
  'disk.clean': a => ({ title: t2('Dọn ổ chính', 'Clear the main disk'), risk: 'medium', minutes: 1, changes: [t2('Xoá image Docker không container nào dùng: 18,4 GB', 'Remove Docker images no container uses: 18.4 GB'), t2('Xoá nhật ký hệ thống cũ hơn 14 ngày: 3,2 GB', 'Remove system logs older than 14 days: 3.2 GB'), t2('Xoá gói cài đặt Ubuntu đã dùng xong: 2,1 GB', 'Remove used Ubuntu packages: 2.1 GB')], warnings: [t2('Không động tới ảnh, database và bản sao lưu.', 'Photos, database and backups are not touched.')],
    steps: [st('img', 'Xoá image Docker không dùng', 'Remove unused Docker images', 'Đo lại dung lượng trống', 'Measure free space again'), st('log', 'Thu gọn nhật ký hệ thống', 'Shrink system logs', 'Đo lại dung lượng trống', 'Measure free space again'), st('apt', 'Xoá gói cài đặt Ubuntu cũ', 'Remove old Ubuntu packages', 'Đo lại dung lượng trống', 'Measure free space again'), st('chk', 'Kiểm tra còn ít nhất 20 GB', 'Check at least 20 GB free', 'Đọc thẳng từ hệ thống tệp', 'Read straight from the filesystem')],
    done() { W.free = 24.9; }, measure: ['Còn trống', 'Free space', '1,2 GB', '24,9 GB'], ok: t2('Ổ chính đã đủ chỗ', 'The main disk has room again'), okd: t2('Còn 24,9 GB, trên mức tối thiểu 20 GB.', '24.9 GB free, above the 20 GB minimum.') }),
  'immich.start': () => ({ title: t2('Khởi động lại Immich', 'Restart Immich'), risk: 'low', minutes: 1, changes: [t2('Khởi động lại đúng bản ' + W.ver, 'Start the same version ' + W.ver)], warnings: [],
    steps: [st('db', 'Kiểm tra database trước khi chạm vào', 'Check the database first', 'Có đủ tệp của database, đúng ổ', 'Database files present, on the right disk'), st('up', 'Khởi động Immich', 'Start Immich', '4 trên 4 dịch vụ chạy ổn 30 giây', '4 of 4 services stable for 30 s', 2800), st('ping', 'Gọi thử Immich', 'Call Immich', 'Immich trả lời hai lần', 'Immich answers twice'), st('cnt', 'Đếm lại ảnh', 'Count the photos', 'So với bản sao lưu tốt gần nhất', 'Compare with the last good backup')],
    done() { W.immich = true; W.updateFailed = false; }, ok: t2('Immich đã chạy lại', 'Immich is running again'), okd: t2('4 dịch vụ chạy, đếm được 48.212 ảnh và video.', '4 services run, 48,212 photos and videos counted.') }),
  'immich.repair': () => ({ ...JOBS['immich.start'](), title: t2('Sửa Immich', 'Repair Immich'), risk: 'medium', minutes: 4, changes: [t2('Tạo lại các dịch vụ của Immich, đúng bản đang ghim', 'Recreate the Immich services on the pinned version')], warnings: [t2('Immich ngừng khoảng 1 phút.', 'Immich is down for about a minute.')], done() { W.immich = true; W.updateFailed = false; W.ver = 'v3.4.3'; } }),
  'backup.mount': () => ({ title: t2('Gắn lại ổ và sao lưu', 'Reconnect the disk and back up'), risk: 'low', minutes: 6, changes: [], warnings: [],
    steps: [st('find', 'Tìm đúng ổ sao lưu', 'Find the backup disk', 'Khớp mã nhận dạng ổ đã đăng ký', 'Matches the registered disk ID', 1500, { fail: () => W.tries++ === 0 }), ...bkSteps()],
    done() { W.backup = true; S.history = history(); }, ok: t2('Đã sao lưu lại được', 'Backup works again'), okd: t2('Bộ mới có database và 48.212 ảnh, đã đọc thử.', 'The new set holds the database and 48,212 photos, and was read back.'),
    bad: t2('Máy vẫn chưa thấy ổ sao lưu', 'The server still cannot see the backup disk'), badd: t2('Chưa có gì thay đổi. Rút dây USB, cắm sang cổng khác, chờ đèn ổ sáng rồi thử lại.', 'Nothing was changed. Unplug the USB cable, use another port, wait for the disk light, then try again.') }),
  'backup.run': () => ({ title: t2('Sao lưu ngay', 'Back up now'), risk: 'low', minutes: 5, changes: [], warnings: [], steps: bkSteps(), done() { W.backup = true; S.history = history(); }, ok: t2('Sao lưu xong', 'Backup finished'), okd: t2('Đã đọc thử bộ mới: database và 48.212 ảnh.', 'The new set was read back: database and 48,212 photos.') }),
  'backup.setup': a => ({ title: t2('Bật sao lưu hằng đêm', 'Turn on nightly backup'), risk: 'medium', minutes: 8, changes: [t2('Ghi bản sao vào ổ Elements 4 TB lúc 03:17 mỗi đêm', 'Copy to the Elements 4 TB disk at 03:17 every night')], warnings: [t2('Không định dạng ổ, không xoá gì đang có trên ổ.', 'The disk is not formatted and nothing on it is removed.')], steps: [st('reg', 'Đăng ký ổ sao lưu', 'Register the backup disk', 'Gắn lại được theo mã nhận dạng', 'Mounts again by its ID'), ...bkSteps(), st('tm', 'Hẹn giờ mỗi đêm', 'Schedule every night', 'Lịch kế tiếp đã có', 'The next run is scheduled')], done() { W.backupOn = true; W.backup = true; }, ok: t2('Sao lưu hằng đêm đã bật', 'Nightly backup is on'), okd: t2('Bộ đầu tiên đã đọc thử được.', 'The first set was read back.') }),
  'backup.verify': () => ({ title: t2('Kiểm tra bản sao lưu', 'Verify the backup'), risk: 'low', minutes: 40, changes: [], warnings: [], steps: [st('hash', 'Đọc lại từng tệp', 'Read every file again', 'Mã băm khớp danh mục', 'Hashes match the list', 5200, { gb: 612 })], done() {}, ok: t2('Bản sao lưu đọc được toàn bộ', 'The whole backup is readable'), okd: t2('48.212 tệp khớp mã băm.', '48,212 files match their hashes.') }),
  'backup.restoretest': () => ({ title: t2('Khôi phục thử', 'Test restore'), risk: 'low', minutes: 6, changes: [], warnings: [], steps: [st('tmp', 'Mở một database tạm, tách khỏi Immich', 'Open a throw-away database', 'Không có mạng, không đụng Immich', 'No network, Immich untouched'), st('load', 'Nạp bản sao lưu mới nhất', 'Load the newest backup', 'Không có lỗi lạ khi nạp', 'No unexpected errors', 2600), st('cnt', 'Đếm ảnh và so tệp', 'Count photos and compare files', 'Khớp số ảnh lúc sao lưu', 'Matches the count at backup time'), st('clr', 'Dọn database tạm', 'Remove the throw-away database', 'Không còn gì sót lại', 'Nothing is left behind')], done() {}, ok: t2('Bản sao lưu khôi phục được', 'The backup can be restored'), okd: t2('Đếm được 48.212 ảnh trong bản nạp thử.', '48,212 photos counted in the test copy.') }),
  'immich.update': a => ({ title: t2('Cập nhật Immich lên ' + (a.version || 'v3.4.3'), 'Update Immich to ' + (a.version || 'v3.4.3')), risk: 'high', minutes: 8, changes: [t2('Sao lưu mới, đọc thử được mới đi tiếp', 'Fresh backup, continue only if it reads back'), t2('Tải và khởi động bản ' + (a.version || 'v3.4.3'), 'Download and start ' + (a.version || 'v3.4.3'))], warnings: [t2('Immich ngừng khoảng 2 phút.', 'Immich is down for about 2 minutes.'), t2('Database chuyển đổi một chiều. Muốn quay về phải khôi phục bản sao lưu.', 'The database conversion is one-way. Going back means restoring the backup.')],
    steps: [st('chk', 'Kiểm tra máy đủ điều kiện', 'Check the server is ready', 'Immich khoẻ, đủ chỗ trống', 'Immich healthy, enough space'), st('bk', 'Sao lưu trước khi cập nhật', 'Back up first', 'Bộ mới đã đọc thử được', 'The new set was read back', 2400), st('dl', 'Tải bản mới', 'Download', 'Đúng mã băm đã công bố', 'Matches the published hash', 7000, { gb: 1.9 }), st('mig', 'Khởi động và chuyển đổi database', 'Start and convert the database', 'Database báo đã xong', 'The database reports it is done', 5200, { nr: 1 }), st('ver', 'Kiểm tra bản mới', 'Check the new version', 'Trả lời, đúng phiên bản, đủ ảnh', 'Answers, right version, all photos', 2600, { fail: () => sc === 'updatefail' && !W.updateFailed })],
    done() { W.ver = a.version || 'v3.4.3'; if (sc === 'patch' || sc === 'update') sc = 'ok'; }, failed() { W.updateFailed = true; W.immich = false; }, ok: t2('Immich đã lên ' + (a.version || 'v3.4.3'), 'Immich is now ' + (a.version || 'v3.4.3')), okd: t2('Trả lời bình thường, đếm đủ 48.212 ảnh và video.', 'It answers, and all 48,212 photos and videos are counted.'), bad: t2('Bản mới chưa trả lời', 'The new version does not answer'), badd: t2('Bản sao lưu làm trước khi cập nhật vẫn còn. Đừng đổi về bản cũ. Bấm Sửa ở Tổng quan.', 'The backup made before the update is still there. Do not switch back. Use Repair on the overview.') }),
  'immich.setup': a => ({ title: t2('Cài Immich', 'Install Immich'), risk: 'high', minutes: 10, changes: [], warnings: [], steps: [st('dk', 'Cài Docker', 'Install Docker', 'Chạy thử được một container', 'A test container runs', 2400), st('dl', 'Tải Immich v3.4.3', 'Download Immich v3.4.3', 'Đúng mã băm đã công bố', 'Matches the published hash', 5200, { gb: 1.9 }), st('up', 'Khởi động Immich', 'Start Immich', '4 trên 4 dịch vụ chạy', '4 of 4 services run', 2200), ...(a.remote === 'tailscale' ? [st('ts', 'Mở truy cập từ xa qua Tailscale', 'Open remote access through Tailscale', 'Địa chỉ riêng mở được, cổng ngoài vẫn đóng', 'Private address works, public ports closed', 2000, { link: 1 })] : []), ...(a.backup && a.backup !== 'later' ? [st('bk', 'Bật sao lưu và chạy thử', 'Turn on backup and test it', 'Bộ đầu tiên đọc thử được', 'The first set was read back', 2200)] : []), st('fin', 'Kiểm tra lần cuối', 'Final check', 'Immich trả lời trên máy này', 'Immich answers on this server')],
    done() { W.installed = true; W.immich = true; W.remote = a.remote === 'tailscale'; W.backupOn = W.backup = !!(a.backup && a.backup !== 'later'); }, ok: t2('Immich đã cài xong', 'Immich is installed'), okd: t2('Mọi bước đã được kiểm tra lại.', 'Every step was checked.') }),
};
function bkSteps() { return [st('dump', 'Sao lưu database', 'Back up the database', 'Tệp nén đọc được từ đầu đến cuối', 'The archive reads from start to end', 2200), st('copy', 'Chép ảnh mới', 'Copy new photos', 'Đếm lại số tệp ở hai bên', 'Count files on both sides', 3400, { gb: 12.6 }), st('test', 'Kiểm tra bộ sao lưu', 'Check the backup set', 'Số ảnh khớp Immich', 'Photo count matches Immich')]; }
for (const id of ['docker.start', 'data.mount', 'backup.timer', 'tailscale.up', 'tailscale.serve', 'tool.update']) JOBS[id] = () => ({ title: t2('Thao tác mẫu: ' + id, 'Sample action: ' + id), risk: id === 'tool.update' ? 'high' : 'low', minutes: 1, changes: [], warnings: [], steps: [st('a', 'Thực hiện', 'Do it', 'Đo lại', 'Measure again')], done() { if (id.startsWith('tailscale')) W.remote = true; }, ok: t2('Đã xong', 'Done'), okd: t2('Đã đo lại sau khi làm.', 'Measured again afterwards.') });

function play(action, args, from = 0) {
  const j = JOBS[action](args), id = 'j' + Date.now(), t0 = now();
  S.job = App.newJob({ id, action, args, device: App.t('Trình duyệt này', 'This browser'), title: j.title, risk: j.risk, state: 'running', started_at: t0, ended_at: null });
  const emit = e => App.applyEvents(S.job, [{ t: now(), ...e }]);
  emit({ type: 'steps', steps: j.steps.map(({ id, title, check }) => ({ id, title, check })) });
  let i = 0, el = 0; for (; i < from; i++) emit({ type: 'step', id: j.steps[i].id, state: 'ok' });
  const begin = () => { const s = j.steps[i]; if (s.nr) emit({ type: 'no_return', id: s.id }); emit({ type: 'step', id: s.id, state: 'run' }); if (s.link) emit({ type: 'link', url: 'https://login.tailscale.com/a/vi-du', title: t2('Đăng nhập Tailscale', 'Sign in to Tailscale') }); emit({ type: 'log', line: `[demo] ${s.id}` }); };
  const end = (state, title, detail) => { clearInterval(timer); timer = null; emit({ type: 'result', state, title, detail }); S.activity = [{ at: now(), device: App.t('Trình duyệt này', 'This browser'), title: j.title, state }, ...(S.activity || [])]; measure(); App.say(App.T(title)); App.render(); };
  begin(); measure(); clearInterval(timer);
  timer = setInterval(() => {
    const s = j.steps[i]; el += 200 * SPEED;
    if (s.gb) emit({ type: 'progress', id: s.id, done: +(s.gb * Math.min(1, el / s.ms)).toFixed(1), total: s.gb, unit: 'GB' });
    if (el >= s.ms) {
      el = 0;
      if (s.fail && s.fail()) { emit({ type: 'step', id: s.id, state: 'fail' }); if (j.failed) j.failed(); return end('verify_failed', j.bad || t2('Chưa đạt', 'Not achieved'), j.badd || t2('', '')); }
      emit({ type: 'step', id: s.id, state: 'ok' }); i++;
      if (i >= j.steps.length) { j.done(); if (j.measure) emit({ type: 'measure', label: t2(j.measure[0], j.measure[1]), before: j.measure[2], after: j.measure[3] }); return end('succeeded', j.ok, j.okd); }
      begin(); App.say(App.T(j.steps[i].title));
    }
    App.render();
  }, 200);
  App.render(); return id;
}

/* ---------- the data interface ---------- */
const fail = (code, vi, en) => { const e = new Error(code); e.code = code; e.text = t2(vi, en); return Promise.reject(e); };
App.data = {
  demo: true,
  async init() { reset(SC.some(x => x[0] === App.query.get('s')) ? App.query.get('s') : 'ok'); setInterval(() => { if (S.offline) S.age++; else if (++S.age >= 30) measure(); App.render(); }, 1000); },
  async refresh() { if (S.offline) return; measure(); S.history = history(); App.render(); },
  async history() { return S.history; }, async activity() { return S.activity; },
  async plan(action, args) { if (App.busy()) return fail('BUSY', 'Đang có việc khác chạy. Đợi việc đó xong.', 'Another operation is running. Wait for it to finish.'); const j = JOBS[action](args || {}), id = 'p' + Math.random(); plans[id] = { action, args: args || {} }; return { plan_id: id, expires_at: now() + 300, plan: { action, risk: j.risk, title: j.title, changes: j.changes, warnings: j.warnings, minutes: j.minutes } }; },
  async run(plan_id, pin) { const p = plans[plan_id]; if (!p) return fail('PLAN_EXPIRED', 'Kế hoạch đã hết hạn. Làm lại từ đầu.', 'The plan expired. Start again.'); if (JOBS[p.action](p.args).risk === 'high' && !/^\d{6}$/.test(pin || '')) return fail('PIN_WRONG', 'Mã PIN gồm 6 số. Bản mẫu nhận 6 số bất kỳ.', 'The PIN has 6 digits. The mockup accepts any 6.'); delete plans[plan_id]; return { job_id: play(p.action, p.args) }; },
  async setPin(pin) { if (/^(\d)\1{5}$/.test(pin) || '0123456789012345'.includes(pin) || '9876543210987654'.includes(pin) || !/^\d{6}$/.test(pin)) return fail('PIN_WEAK', 'Chọn 6 số khó đoán hơn, không phải dãy liền hoặc toàn một số.', 'Choose a less obvious PIN.'); S.session.pin_set = true; W.pin = true; },
  async pair(code, device) { if (!/^[A-Z0-9-]{6,}$/i.test(code)) return fail('CODE_WRONG', 'Mã không đúng hoặc đã hết hạn. Lấy mã mới bằng lệnh bên dưới.', 'Wrong or expired code. Get a new one with the command below.'); S.session = { paired: true, csrf: 'demo', device: { id: 'd1', name: device || App.t('Thiết bị này', 'This device') }, pin_set: false }; W.pin = false; App.render(); },
  async devices() { return [{ id: 'd1', name: S.session.device ? S.session.device.name : '', last_seen: now(), current: true }, { id: 'd2', name: App.t('Điện thoại của Dat', "Dat's phone"), last_seen: now() - 5 * H, current: false }]; },
  async revoke() { App.toast(App.t('Bản thật sẽ gỡ thiết bị này.', 'The real page removes this device.')); }, async logout() { S.session = { paired: false }; App.render(); },
  adminCreated() { W.admin = true; measure(); App.render(); },
};
App.region('demo', () => `<div><span>${App.t('Bản mẫu, số liệu giả, không chạy lệnh nào.', 'Mockup with sample data; no command runs.')}</span><label>${App.t('Tình huống', 'Situation')} <select id="demo-sc">${SC.map(([k, l]) => `<option value="${k}" ${k === (App._sc || App.query.get('s') || 'ok') ? 'selected' : ''}>${App.T(l)}</option>`).join('')}</select></label></div>`);
document.addEventListener('change', e => { if (e.target.id === 'demo-sc') { App._sc = e.target.value; reset(App._sc); if (location.hash && location.hash !== '#home') location.hash = 'home'; else App.route(); } });
})();
