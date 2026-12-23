/* Activity log: what was done, when, from which device, and whether the machine was measured again afterwards. */
(() => {
  'use strict';
  const App = window.App, t = App.t, esc = App.esc;
  const L = { items: null, error: null, busy: false, show: 'all', device: '' };

  // Only "succeeded" means that the result was measured. Every other state says so in words, not by colour alone.
  const STATE = {
    succeeded: ['ok', 'check', () => t('Đã xác minh', 'Verified')],
    verify_failed: ['warn', 'alert', () => t('Đã làm, chưa đạt khi đo lại', 'Done, but the check did not pass')],
    failed: ['bad', 'alert', () => t('Không xong', 'Not completed')],
    interrupted: ['warn', 'alert', () => t('Bị ngắt giữa chừng', 'Interrupted')],
    needs_reboot: ['warn', 'refresh', () => t('Chờ khởi động lại máy', 'Waiting for a restart')],
    running: ['run', 'refresh', () => t('Đang chạy', 'Running')],
    unknown: ['none', 'wait', () => t('Không rõ kết quả', 'Result unknown')]
  };
  // The server keeps "ok" for events that change nothing on the machine, such as pairing a device.
  const stateOf = s => s === 'ok' ? 'succeeded' : STATE[s] ? s : 'unknown';
  const good = i => stateOf(i.state) === 'succeeded', running = i => stateOf(i.state) === 'running';

  async function load() {
    if (L.busy) return; L.busy = true; L.error = null;
    try { const r = await App.data.activity(); L.items = (Array.isArray(r) ? r : (r && r.items) || []).slice().sort((a, b) => b.at - a.at); }
    catch (e) { L.error = App.kit.err(e); }
    L.busy = false; if (App.s.view === 'log') App.render();
  }

  const FILTERS = () => [['all', t('Tất cả', 'All'), () => true], ['todo', t('Cần xem lại', 'Needs a look'), i => !good(i) && !running(i)], ['ok', t('Đã xác minh', 'Verified'), good]];

  function filters(items) {
    const devs = [...new Set(items.map(i => i.device).filter(Boolean))];
    return `<div class="lg-bar"><div class="lg-seg" role="group" aria-label="${t('Lọc theo kết quả', 'Filter by result')}">${FILTERS().map(([id, name, f]) =>
      `<button type="button" id="lg-f-${id}" data-a="log.show:${id}" aria-pressed="${L.show === id}">${name} <span class="lg-n">${App.num(items.filter(f).length)}</span></button>`).join('')}</div>
      ${devs.length > 1 ? `<label class="lg-dev"><span>${t('Thiết bị', 'Device')}</span><select id="lg-dev"><option value="">${t('Mọi thiết bị', 'Any device')}</option>${devs.map(d => `<option value="${esc(d)}" ${d === L.device ? 'selected' : ''}>${esc(d)}</option>`).join('')}</select></label>` : ''}</div>`;
  }

  const row = i => {
    const st = STATE[stateOf(i.state)];
    return `<li class="lg-row is-${st[0]}"><span class="lg-ic">${App.ic(st[1], 20)}</span>
      <time class="lg-at" datetime="${new Date(i.at * 1000).toISOString()}">${App.clock(i.at)}</time>
      <div class="lg-what"><strong>${esc(App.T(i.title))}</strong><span class="lg-by">${i.device ? t('Từ ', 'From ') + esc(i.device) : t('Máy tự chạy', 'Started by the server')}</span></div>
      <span class="lg-st">${st[2]()}</span></li>`;
  };

  function list(all) {
    const f = FILTERS().find(x => x[0] === L.show)[2], items = all.filter(i => f(i) && (!L.device || i.device === L.device));
    if (!items.length) return `<div class="x-empty"><h2>${t('Không có việc nào khớp bộ lọc', 'Nothing matches this filter')}</h2><p>${t(`Nhật ký vẫn còn ${App.num(all.length)} việc khác.`, `The log still holds ${App.num(all.length)} other entries.`)}</p><button type="button" class="btn" data-a="log.reset">${t('Bỏ lọc', 'Clear the filter')}</button></div>`;
    const days = []; for (const i of items) { const d = App.date(i.at); if (!days.length || days[days.length - 1][0] !== d) days.push([d, []]); days[days.length - 1][1].push(i); }
    return days.map(([d, xs]) => `<section class="lg-day"><h2>${d}</h2><ol>${xs.map(row).join('')}</ol></section>`).join('');
  }

  App.view('log', {
    title: () => t('Nhật ký', 'Activity'), wide: true,
    render() {
      let body;
      if (L.error) body = `<div class="x-empty" role="alert"><h2>${t('Chưa đọc được nhật ký', 'The log could not be read')}</h2><p>${esc(L.error)}</p><p>${t('Các việc đã làm vẫn được ghi trên máy chủ.', 'Past work is still recorded on the server.')}</p><button type="button" class="btn" data-a="log.load">${t('Đọc lại', 'Try again')}</button></div>`;
      else if (!L.items) body = `<div class="x-wait" role="status">${t('Đang đọc nhật ký', 'Reading the log')}</div>`;
      else if (!L.items.length) body = `<div class="x-empty"><h2>${t('Chưa có việc nào', 'Nothing here yet')}</h2><p>${t('Trang này chưa làm thay đổi gì trên máy. Khi bạn sửa lỗi, sao lưu hay cập nhật, từng việc sẽ hiện ở đây.', 'This page has not changed anything on the server. Fixes, backups and updates will be listed here.')}</p></div>`;
      else body = filters(L.items) + list(L.items);
      return `<div class="x-page"><header class="x-head"><h1>${t('Nhật ký', 'Activity')}</h1><p>${t('Việc gì, lúc nào, từ thiết bị nào, và máy đã đo lại chưa.', 'What was done, when, from which device, and whether it was measured again.')}</p></header>${body}
        ${App.s.tech ? `<p class="x-note">${t('Nhật ký đầy đủ của công cụ nằm trên máy chủ:', 'The full log of the tool is on the server:')} <code>/var/log/izz-immich.log</code></p>` : ''}</div>`;
    },
    mounted(el) {
      if (!L.items && !L.error) load();
      const s = el.querySelector('#lg-dev'); if (s) s.addEventListener('change', () => { L.device = s.value; App.render(); });
    }
  });
  App.on('log.show', id => { L.show = id; App.render(); });
  App.on('log.reset', () => { L.show = 'all'; L.device = ''; App.render(); });
  App.on('log.load', () => { L.error = null; L.items = null; App.render(); });
  // The list is read again on every visit and when a job ends, so that it never shows less than what was done.
  let seen = '';
  App.onRender(() => { const j = App.s.job && App.s.job.job, k = App.s.view + (j ? j.id + j.state : ''); if (k === seen) return; seen = k; if (App.s.view === 'log' && L.items) load(); });
})();
