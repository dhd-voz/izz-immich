/* The real data source: HTTP API of web/server.py (docs/CONTRACT.md 5). Same interface as 05-demo.js.

   Who we are is in two halves: an HttpOnly cookie that no script can read, and a private key that no script can
   export, kept by the browser in IndexedDB. The cookie alone gives a challenge; signing it gives the token for this
   page. A stolen cookie is useless without that key. It is no protection against another program that once answered at
   this address: for the browser that is this page. See the top of web/server.py for what is done about it.

   Errors: an answer of the server has .code and .text {vi,en}. Without an answer there is no .text and .code is
   NETWORK or TIMEOUT: then nobody knows whether the request arrived, and nothing here sends a POST twice. */
(() => {
'use strict';
const App = window.App, S = App.s;
const STALE = 120;                                  // seconds; the collector measures every 30
const EVERY = { status: 10e3, away: 15e3, job: 1e3, tick: 1e3 };
let csrf = '';
let measured = null;                                // {age, at}: age of the measurement when it arrived, and our clock then
let following = '', failed = 0, last = 0, timer = 0;

/* ---------- requests ---------- */
const lost = code => Object.assign(new Error(code), { code });
async function send(method, path, body, seconds = 12) {
  const headers = {};
  if (csrf) headers['X-Izz-Csrf'] = csrf;
  if (method === 'POST') headers['Content-Type'] = 'application/json';
  const stop = new AbortController(), t = setTimeout(() => stop.abort(), seconds * 1000);
  let r, j;
  try {
    r = await fetch(path, { method, headers, body: method === 'POST' ? JSON.stringify(body || {}) : undefined, signal: stop.signal, cache: 'no-store', credentials: 'same-origin', redirect: 'error' });
    j = await r.json();
  } catch { throw lost(stop.signal.aborted ? 'TIMEOUT' : 'NETWORK'); } finally { clearTimeout(t); }
  if (r.ok && j && typeof j === 'object') return j;
  if (!j || typeof j.error !== 'string' || !j.message) throw lost('NETWORK');       // something else answers on this address
  if (j.error === 'OFF') location.reload();          // switched off at the server: show the notice it has instead of old numbers
  const e = lost(j.error); e.text = j.message; e.status = r.status; throw e;
}
/* ---------- the key of this device ---------- */
const ECDSA = { name: 'ECDSA', namedCurve: 'P-256', hash: 'SHA-256' };
const keys = fn => new Promise((ok, no) => {
  const r = indexedDB.open('izz-immich', 1);
  r.onupgradeneeded = () => r.result.createObjectStore('keys');
  r.onerror = () => no(r.error);
  r.onsuccess = () => {
    const db = r.result, tx = db.transaction('keys', 'readwrite'), q = fn(tx.objectStore('keys'));
    tx.oncomplete = () => { db.close(); ok(q && q.result); };
    tx.onerror = tx.onabort = () => { db.close(); no(tx.error); };
  };
});
const b64 = raw => btoa(String.fromCharCode(...new Uint8Array(raw))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const sign = (key, text) => crypto.subtle.sign(ECDSA, key, new TextEncoder().encode(text));
/* Not exportable, stored, and tried out as it came back from the store: a device whose key is gone after a reload
   is no use. There is no weaker way in for a browser that cannot do this. */
async function newKey() {
  try {
    const pair = await crypto.subtle.generateKey(ECDSA, false, ['sign', 'verify']);
    await keys(s => s.put(pair.privateKey, 'new'));
    const key = await keys(s => s.get('new'));
    if (key.extractable || !await crypto.subtle.verify(ECDSA, pair.publicKey, await sign(key, 'x'), new TextEncoder().encode('x'))) throw new Error('key');
    return { key, pub: b64(await crypto.subtle.exportKey('raw', pair.publicKey)) };
  } catch (e) {
    console.warn('izz-immich:', e);
    throw Object.assign(lost('NO_WEBCRYPTO'), { text: {
      vi: 'Trình duyệt này không giữ được khoá bảo mật nên không ghép được. Hãy cập nhật trình duyệt, tắt chế độ ẩn danh, và mở trang bằng địa chỉ http://127.0.0.1 hoặc https.',
      en: 'This browser cannot keep a security key, so it cannot be paired. Update the browser, leave private mode, and open the page at http://127.0.0.1 or https.' } });
  }
}
/* The marker tells the other tabs of this browser; it is no secret. */
async function forgetKey() { App.store.set('device', ''); try { await keys(s => s.clear()); } catch (e) { console.warn('izz-immich:', e); } unpaired(); }

/* The token of an open page ends after 15 quiet minutes. The server refuses such a request before doing
   anything, so it is safe to renew the token and send the same request again, once. */
async function call(method, path, body, seconds) {
  try { return await send(method, path, body, seconds); }
  catch (e) {
    if (e.code === 'NOT_PAIRED') { unpaired(); throw e; }
    if (e.code !== 'CSRF') throw e;
    await session(); if (!S.session.paired) throw e;
    return send(method, path, body, seconds);
  }
}
let opening = null;
const session = () => opening || (opening = (async () => {
  let j = await send('GET', '/api/session');
  if (j.challenge) {
    const me = await keys(s => s.get('device')).catch(() => null);
    if (me && me.id === j.device.id) {
      const signature = b64(await sign(me.key, `izz-immich session 1\n${location.origin}\n${me.id}\n${j.challenge}`));      // the same text as in web/server.py
      try { j = await send('POST', '/api/session', { challenge: j.challenge, signature }); } catch (e) { if (e.code !== 'NOT_PAIRED') throw e; }
    }
  }
  if (j.paired) { csrf = j.csrf; S.session = { ...j, pin_set: j.pin_set == null && S.session && S.session.paired ? S.session.pin_set : j.pin_set }; } else unpaired();
})().finally(() => { opening = null; }));
function unpaired() {
  csrf = ''; following = ''; measured = null;
  S.session = { paired: false }; S.status = S.history = S.activity = S.job = null; S.age = null; S.stale = false;
  App.render();
}

/* ---------- how old, how sure ---------- */
function clock() {                                  // true when the page has to be drawn again
  const stale = S.stale, known = S.age != null;
  // performance.now() may stand still while a computer sleeps, Date.now() may be changed: take the larger one.
  S.age = measured ? Math.round(measured.age + Math.max(0, (performance.now() - measured.mono) / 1000, (Date.now() - measured.wall) / 1000)) : null;
  S.stale = S.offline || !!(S.session && S.session.paired) && (S.age == null || S.age > STALE);
  return stale !== S.stale || known !== (S.age != null);
}
function online(yes) {
  if (yes) { failed = 0; if (S.offline) { S.offline = false; return true; } return false; }
  failed++; if (S.offline) return false; S.offline = true; return true;
}
const isLost = e => !e.text;

/* ---------- reading ---------- */
async function readStatus() {
  try {
    const s = await call('GET', '/api/status'), fresh = !S.status || S.status.measured_at !== s.measured_at;
    const { age_s, ...status } = s;
    measured = { age: age_s, mono: performance.now(), wall: Date.now() }; S.status = status;
    return fresh;
  } catch (e) {
    if (isLost(e)) throw e;
    // The server answers but has no measurement: the old one stays on the page and grows old.
    return false;
  }
}
async function readHistory() { S.history = await call('GET', '/api/history?days=30'); return S.history; }
async function readActivity() { S.activity = (await call('GET', '/api/activity')).items; return S.activity; }
async function readCurrent() {
  const { job } = await call('GET', '/api/jobs/current');
  if (job && (!S.job || S.job.job.id !== job.id)) { S.job = App.newJob(job); follow(job.id); }
  else if (job && S.job.job.state === 'running') follow(job.id);
}

/* One reading at a time; everyone who asks meanwhile gets the same answer. It never rejects: S.offline and S.stale say it. */
let reading = null, historyAt = 0;
function refresh(all = true) {
  if (reading) return reading;
  return reading = (async () => {
    let draw = false;
    try {
      if (!S.session || !S.session.paired || !csrf) { await session(); draw = true; }
      if (S.session.paired) {
        draw = await readStatus() || draw;
        await readCurrent();
        // Side information: its failure must not make the state of the server look unknown.
        const side = [];
        if (all || Date.now() - historyAt > 6e5) { historyAt = Date.now(); side.push(readHistory(), readActivity()); }
        for (const r of await Promise.allSettled(side)) { if (r.status === 'rejected') { if (isLost(r.reason)) throw r.reason; historyAt = 0; console.warn('izz-immich:', r.reason.code); } else draw = true; }
      }
      draw = online(true) || draw;
    } catch (e) {
      if (isLost(e)) draw = online(false) || draw;
      else { draw = online(true) || draw; console.warn('izz-immich:', e.code); }
    }
    last = Date.now(); if (clock() || draw || all) App.render();
  })().finally(() => { reading = null; });
}

/* ---------- a running job: read its events from where we are ---------- */
async function follow(id) {
  if (following === id) return; following = id;
  let bad = 0;
  while (following === id) {
    const j = S.job; if (!j || j.job.id !== id) break;
    try {
      const at = j.next, r = await call('GET', `/api/jobs/${encodeURIComponent(id)}?offset=${at}`);
      if (following !== id || S.job !== j) break;
      const changed = r.events.length || r.job.state !== j.job.state || S.offline;
      bad = 0; online(true); clock();
      const before = j.steps.find(x => x.state === 'run');
      j.next = r.next; App.applyEvents(j, r.events); j.job = r.job;     // job.json has the last word on how it ended
      const now = j.steps.find(x => x.state === 'run');
      if (now && now !== before) App.say(App.T(now.title));
      if (changed) App.render();
      if (r.job.state !== 'running' && !r.events.length) {              // ended, and nothing left to read
        following = ''; if (j.result) App.say(App.T(j.result.title));
        settle(); break;
      }
      if (r.events.length && r.job.state !== 'running') continue;
    } catch (e) {
      if (following !== id) break;
      if (isLost(e)) { if (++bad > 1 && online(false)) { clock(); App.render(); } }
      else if (e.code === 'BAD_REQUEST' && j.next) { S.job = App.newJob(j.job); }      // the file is shorter than what we read: start over
      else if (e.code !== 'SLOW_DOWN' && ++bad > 5) { console.warn('izz-immich:', e.code); following = ''; break; }
    }
    await new Promise(ok => setTimeout(ok, Math.min(EVERY.job * (1 + bad * 2), EVERY.away) * (document.hidden ? 5 : 1)));
  }
}
/* The numbers on the page are from before the job until the collector has measured again. */
function settle() { for (const s of [1, 15, 35, 60]) setTimeout(() => { if (!document.hidden) refresh(s !== 15); }, s * 1000); }

/* ---------- keeping up ---------- */
function tick() {
  if (clock()) App.render();
  if (document.hidden) return;                      // a page nobody looks at lets its token run out
  if (Date.now() - last > (S.offline ? EVERY.away : EVERY.status) && (S.offline || !S.session || S.session.paired)) refresh(false);
}
document.addEventListener('visibilitychange', () => { if (!document.hidden && Date.now() - last > 3000) refresh(false); });
addEventListener('online', () => refresh(false));
/* Paired, or removed, in another tab of this browser. */
addEventListener('storage', e => { if (e.key === 'izz-device') { unpaired(); refresh(); } });

/* ---------- the data interface ---------- */
App.data = {
  async init() {
    await refresh();
    if (!timer) timer = setInterval(tick, EVERY.tick);
  },
  refresh: () => refresh(),
  history: readHistory, activity: readActivity,
  plan: (action, args) => call('POST', '/api/plan', { action, args: Object.fromEntries(Object.entries(args || {}).map(([k, v]) => [k, String(v)])) }, 100),
  async run(plan_id, pin) {
    const r = await call('POST', '/api/run', pin ? { plan_id, pin } : { plan_id }, 100);
    try {
      const { job } = await call('GET', `/api/jobs/${encodeURIComponent(r.job_id)}?offset=0`);
      S.job = App.newJob(job);
    } catch (e) {
      // It did start. The details follow with the first events.
      S.job = App.newJob({ id: r.job_id, action: '', args: {}, device: '', title: { vi: 'Đang bắt đầu', en: 'Starting' }, risk: 'low', state: 'running', started_at: Math.floor(Date.now() / 1000), ended_at: null });
    }
    following = ''; follow(r.job_id); App.render(); return r;
  },
  /* The PIN is set at the terminal of the server. This asks again whether there is one. */
  async pinCheck() { await session(); App.render(); return !!S.session.pin_set; },
  async pair(code, device) {
    const { key, pub } = await newKey();
    const j = await send('POST', '/api/pair', { code, device: device || '', key: pub });
    csrf = j.csrf; S.session = j; online(true);
    await keys(s => { s.put({ id: j.device.id, key }, 'device'); return s.delete('new'); });
    App.store.set('device', j.device.id);
    await refresh();
  },
  async devices() { return (await call('GET', '/api/devices')).devices; },
  async revoke(id, pin) { await call('POST', '/api/devices/revoke', pin ? { id, pin } : { id }); if (S.session.device && S.session.device.id === id) await forgetKey(); },
  async logout() {
    try { await call('POST', '/api/logout', {}); }
    catch (e) { if (e.code !== 'NOT_PAIRED') { if (e.code === 'NOT_SAVED') await forgetKey(); throw e; } }
    await forgetKey();
  },
  async adminCreated() { await refresh(); },
};
})();
