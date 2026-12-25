/* Work: ask for the plan, confirm by risk, run, and show every step until the result was measured. */
(() => {
'use strict';
const App = window.App, S = App.s, t = App.t, T = App.T, esc = App.esc, ic = App.ic, $ = App.$;

/* ---------- what went wrong, in words ---------- */
/* An answer from the server carries .text. Without it nobody knows whether the request arrived. */
const answered = e => !!(e && e.text) && !/^(NETWORK|OFFLINE|TIMEOUT|LOST|HELPER_TIMEOUT)$/.test(e.code || '');
const refuse = r => { const x = r && r.error ? r : r && r.plan && r.plan.error ? r.plan : null; if (x) throw Object.assign(new Error(x.error), { code: x.error, text: x.message }); return r; };
function explain(e, running) {
  if (!answered(e)) return running
    ? [t('Không rõ việc đã bắt đầu chưa', 'Not sure if this started'), t('Mất kết nối đúng lúc gửi. Đừng bấm lại ngay. Khi nối lại được, trang sẽ hiện việc đang chạy nếu có.', 'The connection dropped while sending. Don\'t press it again yet. Once you\'re reconnected, any running job will show up here.')]
    : [t('Chưa nối được tới máy chủ', 'Can\'t reach the server'), t('Chưa có gì thay đổi. Kiểm tra máy chủ đang bật và đường kết nối còn mở, rồi thử lại.', 'Nothing was changed. Make sure the server is on and you\'re connected, then try again.')];
  return [t('Chưa bắt đầu được', 'Couldn\'t start'), T(e.text) + ' ' + t('Chưa có gì thay đổi trên máy.', 'Nothing was changed on the server.')];
}
function showError(e, running) {
  const [title, text] = explain(e, running), busy = App.busy();
  P = null;
  App.dialog({ title, body: `<p>${esc(text)}</p>${S.tech && e && e.code ? `<p class="small dim">${esc(e.code)}</p>` : ''}`, actions: busy ? [{ label: t('Xem việc đang chạy', 'View progress'), a: 'job-open' }] : [] });
  if (!answered(e) && running) Promise.resolve(App.data.refresh()).catch(() => { /* the page already says that the connection is lost */ });
}

/* ---------- plan -> confirm -> run ---------- */
let P = null;                                                   // the plan on screen: {action,args,id,plan,at,sending}
App.starting = null;
async function getPlan(action, args) { const r = refuse(await App.data.plan(action, args)); return { action, args, id: r.plan_id, plan: r.plan, at: performance.now() }; }
const same = (a, b) => JSON.stringify([a.risk, a.changes, a.warnings]) === JSON.stringify([b.risk, b.changes, b.warnings]);

App.start = async (action, args = {}, btn = null) => {
  if (App.starting) return;
  if (App.busy()) return showError({ code: 'BUSY', text: { vi: 'Đang có việc khác chạy. Đợi việc đó xong rồi làm tiếp.', en: 'Another operation is running. Wait for it to finish.' } });
  App.starting = btn || action; App.render();
  try {
    P = await getPlan(action, args || {});
    if (P.plan.risk === 'low') await send('');
    else if (P.plan.risk === 'high' && S.session && S.session.pin_set === false) askNewPin();
    else confirm();
  } catch (e) { showError(e, !!(P && P.sending)); }
  App.starting = null; App.render();
};
App.on('start', (action, el) => { let a = {}; try { a = JSON.parse(el.dataset.args || '{}'); } catch { a = {}; } App.start(action, a, el.id); });
App.on('fix', code => { const i = App.issue(code); if (i && i.action) App.start(i.action.id, i.action.args, 'fix-' + code); });

function confirm(note) {
  const { plan, action } = P, high = plan.risk === 'high', [, safe] = App.does(action), ch = plan.changes || [], wa = plan.warnings || [];
  const said = wa.some(w => /không động tới|không định dạng/i.test(w.vi || ''));
  const i = App.problems().find(x => x.action && x.action.id === action && x.severity === 'critical');
  App.dialog({
    title: T(plan.title), close: false,
    body: `<div class="plan">${note ? `<p class="plan-note" role="alert">${esc(note)}</p>` : ''}${plan.minutes ? `<p class="dim">${t(`Mất khoảng ${App.num(plan.minutes)} phút.`, `Takes about ${App.num(plan.minutes)} min.`)}</p>` : ''}
${ch.length ? `<h3>${t('Máy sẽ làm', 'What will happen')}</h3><ol>${ch.map(x => `<li>${esc(T(x))}</li>`).join('')}</ol>` : ''}
${wa.length ? `<h3>${t('Cần biết', 'Good to know')}</h3><ul class="${high ? 'hot' : ''}">${wa.map(x => `<li>${esc(T(x))}</li>`).join('')}</ul>` : ''}
${safe && !said ? `<h3>${t('Không động tới', 'Not touched')}</h3><p>${safe}</p>` : ''}
${high ? `<label class="plan-read"><input type="checkbox" id="plan-read" aria-describedby="plan-err"><span>${t('Tôi đã đọc các điều trên', 'I\'ve read the points above')}</span></label>
<label class="field" for="plan-pin"><span>${t('Mã PIN 6 số', '6-digit PIN')}</span><input id="plan-pin" class="pin" type="password" inputmode="numeric" autocomplete="off" maxlength="6" aria-describedby="plan-err"></label>` : ''}
<p id="plan-err" class="plan-err" role="alert"></p></div>`,
    actions: [{ id: 'plan-go', a: 'plan-go', label: T(plan.title), kind: i ? 'fix' : '' }, { a: 'close-dialog', label: t('Để sau', 'Not now'), kind: 'line' }],
  });
}
const complain = (text, field) => { const e = $('#plan-err'); if (e) e.textContent = text; const f = field && $(field); if (f) f.focus(); };

App.on('plan-go', async () => {
  if (!P || P.sending) return;
  let pin = '';
  if (P.plan.risk === 'high') {
    if (!$('#plan-read').checked) return complain(t('Đánh dấu ô đã đọc rồi bấm lại.', 'Tick the box above first.'), '#plan-read');
    pin = $('#plan-pin').value;
    if (!/^\d{6}$/.test(pin)) return complain(t('Mã PIN gồm đúng 6 số.', 'The PIN must be 6 digits.'), '#plan-pin');
  }
  const b = $('#plan-go'), p = P; b.setAttribute('aria-busy', 'true'); complain('');
  try {
    if (performance.now() - p.at > 280e3 && !await renew(p)) return;             // plans live for 5 minutes
    await send(pin);
  } catch (e) {
    p.sending = false;
    const code = (e && e.code) || '';
    if (answered(e) && /^PLAN/.test(code)) {
      try { if (await renew(p)) await send(pin); } catch (e2) { showError(e2, p.sending); }
    } else if (answered(e) && /PIN|LOCK/.test(code)) {
      const text = T(e.text); try { await renew(p); } catch (e2) { return showError(e2, false); }   // the plan may be spent: a retry needs a new one
      const f = $('#plan-pin'); if (f) f.value = ''; complain(text, '#plan-pin');
    } else showError(e, true);
  } finally { const x = $('#plan-go'); if (x) x.removeAttribute('aria-busy'); }
});
/* A new plan is used in silence only if it says exactly what the person has read. */
async function renew(p) {
  const n = await getPlan(p.action, p.args), ok = same(n.plan, p.plan); if (P !== p) return false; P = n;
  if (!ok) confirm(t('Việc sẽ làm đã thay đổi từ lúc bạn mở. Hãy đọc lại.', 'The plan has changed since you opened this. Please read it again.'));
  return ok;
}
async function send(pin) {
  P.sending = true;
  const r = refuse(await App.data.run(P.id, pin)); P = null; App.closeDialog();
  if (S.view === 'home') { S.sel = null; S.open = '@job'; } else S.open = null;
  if (!S.job || (r && r.job_id && S.job.job.id !== r.job_id)) await Promise.resolve(App.data.refresh()).catch(() => App.toast(t('Đã bắt đầu, đang chờ tiến trình.', 'Started. Waiting for progress.')));
  App.focusNext('job-h'); App.render(); const p = $('#page'); p.scrollTop = 0; scrollTo(0, 0);
}

/* Without a PIN nothing risky can run. It is set at the terminal of the server, never here. */
function askNewPin() {
  App.dialog({ title: t('Đặt mã PIN trước', 'Set a PIN first'), close: false,
    body: `<div class="plan"><p>${t('Việc khó quay lại cần mã PIN 6 số, để người khác cầm máy của bạn không bấm nhầm. Đặt mã trên máy chủ bằng lệnh này:', 'Anything that\'s hard to undo needs a 6-digit PIN, so nobody can start it by accident from your device. Set the PIN on the server with this command:')}</p>${App.kit.cmd('sudo izz-immich web pin-reset')}</div>`,
    actions: [{ id: 'pin-check', a: 'pin-check-plan', label: t('Tôi đã đặt xong', 'Done, I\'ve set it') }, { a: 'close-dialog', label: t('Để sau', 'Not now'), kind: 'line' }] });
}
App.on('pin-check-plan', async () => { if (await App.kit.pinCheck() && P) confirm(); });
document.addEventListener('keydown', ev => { const go = { 'plan-pin': 'plan-go' }[ev.target.id]; if (ev.key === 'Enter' && go) { ev.preventDefault(); App.actions[go](); } });

/* ---------- the job on screen ---------- */
const WORD = {
  running: () => t('Đang chạy', 'Running'), succeeded: () => t('Đã xác minh', 'Done and verified'), verify_failed: () => t('Đã làm, chưa đạt khi đo lại', 'Done, but the problem is still there'),
  failed: () => t('Không xong', 'Failed'), interrupted: () => t('Bị ngắt giữa chừng', 'Interrupted'), needs_reboot: () => t('Chờ khởi động lại máy', 'Restart needed'),
};
const word = s => (Object.hasOwn(WORD, s) ? WORD[s]() : t('Không rõ kết quả', 'Result unknown'));
const live = () => (S.job && S.job.job && !(S.job.job.state !== 'running' && App.store.get('seen-job') === S.job.job.id) ? S.job : null);
/* The step to show: the running or failed one, else the first that is not done. */
const at = j => { const n = j.steps.findIndex(s => s.state === 'run' || s.state === 'fail'); return n >= 0 ? n : j.steps.findIndex(s => s.state !== 'ok'); };
const UNIT = { files: ['tệp', 'files'], photos: ['ảnh', 'photos'], assets: ['ảnh và video', 'photos and videos'], packages: ['gói', 'packages'] };
function amount(p) {
  if (!p || !Number.isFinite(+p.done)) return '';
  if (/^(b|bytes)$/i.test(p.unit)) return +p.total ? `${App.gb(p.done / 1e9)} / ${App.gb(p.total / 1e9)}` : App.gb(p.done / 1e9);
  const d = Number.isInteger(+p.total) && Number.isInteger(+p.done) ? 0 : 1, u = UNIT[p.unit] ? t(...UNIT[p.unit]) : String(p.unit || '');
  return (+p.total && u !== '%' ? `${App.num(p.done, d)} / ${App.num(p.total, d)}` : App.num(p.done, d)) + (u ? ' ' + u : '');
}
const safeUrl = u => { try { const x = new URL(u); return x.protocol === 'https:' ? x.href : null; } catch { return null; } };

const HINT = {
  'backup.mount': () => t('Kiểm tra dây và nguồn của ổ, đổi cổng USB, chờ khoảng 10 giây rồi thử lại.', 'Check the disk\'s cable and power, try another USB port, wait 10 seconds, then try again.'),
  'backup.run': () => t('Kiểm tra ổ sao lưu còn cắm và còn chỗ trống, rồi thử lại.', 'Make sure the backup disk is connected and has free space, then try again.'),
  'disk.clean': () => t('Nếu vẫn thiếu chỗ, chuyển bớt tệp không thuộc Immich sang ổ khác. Đừng xoá tệp trong thư mục của Immich.', 'If space is still low, move files that aren\'t part of Immich to another disk. Don\'t delete anything in the Immich folder.'),
  'system.update': () => t('Kiểm tra máy chủ còn mạng và còn chỗ trống rồi thử lại. Nếu vẫn hỏng, chạy sudo dpkg --configure -a trong terminal của máy chủ.', 'Make sure the server is online and has free space, then try again. If it still fails, run sudo dpkg --configure -a in a terminal on the server.'),
  'tailscale.up': () => t('Liên kết đăng nhập chỉ dùng được một lúc. Thử lại để lấy liên kết mới.', 'Sign-in links expire quickly. Try again to get a new one.'),
};
function outcome(j) {
  const st = j.job.state, r = j.result, again = (label, kind = '') => App.startBtn({ id: 'job-retry', act: j.job.action, args: j.job.args, label, kind });
  const close = (k, l) => `<button type="button" class="btn ${k}" id="job-close" data-a="job-close">${l || t('Xong', 'Done')}</button>`;
  let text = '', acts = '';
  if (st === 'succeeded') {
    const n = App.problems().find(i => i.action || i.guide);
    acts = n ? `<button type="button" class="btn" id="job-next" data-a="job-next:${esc(n.code)}">${t('Tiếp theo: ', 'Next: ')}${esc(T(n.title))}</button>${close('line')}` : close('');
  } else if (st === 'needs_reboot') {
    text = `<p>${t('Lưu mọi việc đang làm trên máy chủ rồi chạy lệnh dưới. Trang này nối lại khi máy bật xong, sau đó bấm Làm tiếp.', 'Save any open work on the server, then run the command below. This page reconnects when the server is back. Then press Continue.')}</p>${App.cmd('sudo reboot', 'job-copy')}`;
    acts = again(t('Làm tiếp', 'Continue')) + close('line', t('Đóng', 'Close'));
  } else if (j.noReturn && j.job.action === 'immich.update') {
    text = `<p>${t('Database có thể đã chuyển sang bản mới. <b>Đừng đổi về bản cũ.</b> Hãy sửa trên bản mới, hoặc chạy lệnh dưới và chọn Sửa lỗi.', 'The database may already have been converted. <b>Don\'t go back to the old version.</b> Repair the new one, or run the command below and choose Repair.')}</p>${App.cmd('sudo izz-immich', 'job-copy')}`;
    const n = App.problems()[0];
    acts = (n ? `<button type="button" class="btn fix" id="job-next" data-a="job-next:${esc(n.code)}">${t('Xem cách sửa', 'See the fix')}</button>` : `<button type="button" class="btn" data-a="refresh" id="job-again">${t('Đo lại', 'Check again')}</button>`) + close('line', t('Đóng', 'Close'));
  } else {
    if (st === 'interrupted') text = `<p>${t('Máy chủ hoặc trang điều khiển đã khởi động lại giữa chừng. Việc này không tự chạy lại.', 'The server or this control panel restarted partway through. The job won\'t resume on its own.')}</p>`;
    else if (!r) text = `<p>${t('Không có kết quả đo lại, nên không coi là đã xong.', 'The result couldn\'t be checked, so this doesn\'t count as done.')}</p>`;
    const h = Object.hasOwn(HINT, j.job.action) && !(r && T(r.detail)) ? HINT[j.job.action]() : ''; if (h) text += `<p>${h}</p>`;
    acts = again(t('Thử lại', 'Try again')) + close('line', t('Đóng', 'Close'));
  }
  return `${r && T(r.detail) ? `<p>${esc(T(r.detail))}</p>` : ''}${text}${j.measures.length ? `<table class="ba"><thead><tr><td></td><th scope="col">${t('Trước', 'Before')}</th><th scope="col">${t('Sau', 'After')}</th></tr></thead><tbody>${j.measures.map(m => `<tr><th scope="row">${esc(T(m.label))}</th><td>${esc(m.before)}</td><td><b>${esc(m.after)}</b></td></tr>`).join('')}</tbody></table>` : ''}<div class="acts">${acts}</div>`;
}

App.panelJob = () => {
  const j = live(); if (!j) return '';
  const st = j.job.state, run = st === 'running', n = j.steps.length, k = at(j), cur = j.steps[k], good = st === 'succeeded', link = run && j.links[j.links.length - 1], href = link && safeUrl(link.url);
  const steps = j.steps.map((s, i) => {
    const state = s.state === 'run' && !run ? 'cut' : s.state;              // a job that ended has no running step
    const w = { ok: t('đã đạt', 'done'), run: t('đang chạy', 'running'), fail: t('không đạt', 'failed'), cut: t('dừng ở đây', 'stopped here') }[state] || t('chưa tới', 'not started');
    const nr = j.noReturn === s.id ? `<li class="nr">${run ? t('Từ đây không dừng được. Đừng tắt máy, đừng rút điện.', 'This can\'t be stopped from here on. Don\'t turn off or unplug the server.') : t('Từ bước này không quay lại được, chỉ có thể sửa tiếp.', 'There\'s no going back from this step.')}</li>` : '';
    return `${nr}<li class="is-${state}" ${state === 'run' ? 'aria-current="step"' : ''}>${ic({ ok: 'check', run: 'spin', fail: 'close', cut: 'close' }[state] || 'wait', 20, state === 'run' ? 'turn' : '')}<div><b>${esc(T(s.title))}</b><span class="sr">, ${w}</span>${T(s.check) ? `<span>${{ ok: t('Đạt: ', 'Checked: '), fail: t('Không đạt: ', 'Failed: '), cut: t('Chưa kiểm: ', 'Not checked: ') }[state] || t('Sẽ kiểm: ', 'To check: ')}${esc(T(s.check))}</span>` : ''}</div>${state === 'run' ? '<span class="amt" data-amt></span>' : ''}</li>`;
  }).join('');
  return `<section class="job" id="job" data-state="${esc(st)}" aria-labelledby="job-h"><div class="job-now"><p class="job-w">${run ? '' : ic(good ? 'check' : 'alert', 20)}<span>${word(st)}</span>${run ? '<span class="el" data-el></span>' : ''}</p>
<h2 id="job-h" tabindex="-1">${esc(T(!run && j.result && T(j.result.title) ? j.result.title : j.job.title))}</h2>
${n ? `<div class="segs" aria-hidden="true">${j.steps.map(s => `<i class="is-${s.state}${j.noReturn === s.id ? ' cutline' : ''}"><u ${s.state === 'run' ? 'data-fill' : ''}></u></i>`).join('')}</div>` : ''}
${run ? `<p class="job-at">${cur ? `${t(`Bước ${k + 1} trên ${n}: `, `Step ${k + 1} of ${n}: `)}${esc(T(cur.title))}` : t('Đang bắt đầu', 'Starting')}</p>` : ''}</div>
${run && S.offline ? `<p class="job-off" role="alert">${t('Mất kết nối. Việc này chạy trên máy chủ, không phụ thuộc trang này. Trang đang nối lại.', 'Connection lost. The job is still running on the server. Reconnecting.')}</p>` : ''}
${link ? `<div class="job-link"><p>${t('Mở liên kết, đăng nhập, rồi quay lại đây. Trang tự biết khi xong.', 'Open the link, sign in, then come back here. This page updates by itself.')}</p>${href ? `<a class="btn" id="job-url" href="${esc(href)}" target="_blank" rel="noopener noreferrer">${esc(T(link.title))}${ic('open', 18)}</a><p class="small dim">${esc(new URL(href).host)}</p>` : `<p class="small dim">${esc(link.url)}</p>`}</div>` : ''}
${run ? '' : `<div class="job-out">${outcome(j)}</div>`}
<ol class="steps">${steps}</ol>${run ? `<p class="small dim">${t('Có thể đóng trang này. Việc vẫn chạy trên máy chủ, mở lại sẽ thấy tiếp.', 'You can close this page. The job keeps running on the server.')}</p>` : ''}
${S.tech ? `<h3>${t('Nhật ký', 'Log')}</h3><pre id="job-log" tabindex="0"></pre>` : ''}</section>`;
};

/* ---------- a bar that keeps the running step in view wherever the panel is not ---------- */
document.body.insertAdjacentHTML('beforeend', '<div id="jobdock"></div>');
const SHOWS = ['home', 'backup', 'update'];
App.region('jobdock', () => {
  const j = live(), guest = document.documentElement.dataset.guest;
  if (!j || S.view === 'setup' || S.view === 'pair' || (S.view === 'home' && guest) || (S.session && S.session.paired === false)) return '';
  const inPage = SHOWS.includes(S.view) && !(S.open && S.open !== '@job') && !(S.view === 'home' && S.sel), st = j.job.state, k = at(j), cur = j.steps[k];
  if (inPage) return '';
  return `<button type="button" id="dock-b" data-a="job-open" data-state="${esc(st)}">${ic(st === 'running' ? 'spin' : st === 'succeeded' ? 'check' : 'alert', 22, st === 'running' ? 'turn' : '')}<span><b>${esc(T(st === 'running' && cur ? cur.title : j.job.title))}</b><span>${st === 'running' ? (cur ? t(`Bước ${k + 1} trên ${j.steps.length}`, `Step ${k + 1} of ${j.steps.length}`) : t('Đang bắt đầu', 'Starting')) + ' <span data-amt></span>' : word(st)}</span></span>${ic('right', 18)}</button>`;
});

App.on('job-open', () => {
  App.closeDialog();
  const show = () => { if (S.view === 'home') { S.sel = null; S.open = '@job'; } else { S.open = null; scrollTo(0, 0); } App.focusNext('job-h'); App.render(); $('#page').scrollTop = 0; };
  if (SHOWS.includes(S.view)) return show();
  addEventListener('hashchange', () => setTimeout(show), { once: true }); App.go('home');
});
const dismiss = () => { if (S.job && !App.busy()) { App.store.set('seen-job', S.job.job.id); S.job = null; } if (S.open === '@job') S.open = null; };
App.on('job-close', () => { dismiss(); App.render(); $('#page').focus({ preventScroll: true }); });
App.on('job-next', code => { dismiss(); App.actions.issue(code); });

/* Numbers that change every second are written straight into the page, so nothing is redrawn and focus stays. */
let said = '';
App.onRender(() => {
  const j = S.job; if (!j || !j.job) return;
  if (!live()) { S.job = null; if (S.open === '@job') S.open = null; App.render(); return; }
  const cur = j.steps.find(s => s.state === 'run'), p = cur && j.progress[cur.id], put = (e, v) => { if (e.textContent !== v) e.textContent = v; };
  document.querySelectorAll('[data-amt]').forEach(e => put(e, amount(p)));
  const f = $('#job [data-fill]'); if (f) { const know = p && +p.total > 0; f.classList.toggle('free', !know); f.style.width = know ? Math.min(100, p.done / p.total * 100) + '%' : ''; }
  const e = $('#job [data-el]'); if (e) {
    const now = S.status && S.status.measured_at && S.age != null ? S.status.measured_at + S.age : Date.now() / 1000, s = Math.max(0, Math.floor(now - j.job.started_at));      // the clock of the server, not of this device
    put(e, j.job.started_at ? (s >= 3600 ? Math.floor(s / 3600) + ':' : '') + String(Math.floor(s / 60) % 60).padStart(s >= 3600 ? 2 : 1, '0') + ':' + String(s % 60).padStart(2, '0') : '');
  }
  const l = $('#job-log'); if (l) { const v = j.log.slice(-80).join('\n') || t('Chưa có dòng nào.', 'Nothing yet.'); if (l.textContent !== v) { const end = l.scrollHeight - l.scrollTop - l.clientHeight < 30; l.textContent = v; if (end) l.scrollTop = l.scrollHeight; } }
  const key = j.job.id + j.job.state + (cur ? cur.id : '');
  if (key !== said) { said = key; App.say(j.job.state === 'running' ? (cur ? T(cur.title) : '') : word(j.job.state) + '. ' + T((j.result && j.result.title) || j.job.title)); }
});
})();
