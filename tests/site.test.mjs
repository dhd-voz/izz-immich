// Release page and Worker: node --test tests/site.test.mjs
// Works on throw-away git repositories; never talks to Cloudflare or GitHub.
import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import worker from '../site/worker.js';
import { build, pack, pin, verify } from '../site/build.mjs';
import { assetsFrom, serve } from '../site/serve.mjs';

const SITE = join(dirname(fileURLToPath(import.meta.url)), '..', 'site');
const ORIGIN = 'https://izz-immich.dhd-690.workers.dev';
const sha = (b) => createHash('sha256').update(b).digest('hex');
const work = mkdtempSync(join(tmpdir(), 'izz-site-'));
test.after(() => rmSync(work, { recursive: true, force: true }));

let n = 0;
// A repository with one tagged release, shaped like the real one.
function repo({ version = '9.8.7', header = version, sums = true, tag = `v${version}` } = {}) {
  const dir = join(work, `r${n++}`);
  cpSync(SITE, join(dir, 'site'), { recursive: true, filter: (p) => !/\/(dist|\.wrangler)(\/|$)/.test(p) });
  const script = `#!/usr/bin/env bash\n# Tiếng Việt\nVERSION="${header}"\necho "ran ${version}"\n`;
  writeFileSync(join(dir, 'izz-immich.sh'), script);
  writeFileSync(join(dir, 'SHA256SUMS'), sums ? `${sha(script)}  izz-immich.sh\n` : `${sha('x')}  README.md\n`);
  const git = (...a) => execFileSync('git', ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...a], { encoding: 'utf8' }).trim();
  git('init', '-q'); git('add', '-A'); git('commit', '-qm', 'release');
  if (tag) git('tag', '-a', tag, '-m', tag);
  const file = join(dir, 'site/release.json');
  const edit = (change) => {
    const r = JSON.parse(readFileSync(file, 'utf8'));
    change(r); writeFileSync(file, JSON.stringify(r));
  };
  return { dir, git, script, edit, out: join(dir, 'site/dist') };
}
function released(opt) {
  const r = repo(opt);
  pin(r.dir, `v${opt?.version ?? '9.8.7'}`);
  r.edit((j) => { j.whats_new.version = j.version; });
  return r;
}
const get = (dir, path, init = {}, origin = ORIGIN) =>
  worker.fetch(new Request(origin + path, { redirect: 'manual', ...init }), { ASSETS: assetsFrom(dir) });

// One good build is shared by the read-only cases.
const good = released();
build({ repoDir: good.dir });
const page = readFileSync(join(good.out, 'vi.html'), 'utf8');
const en = readFileSync(join(good.out, 'en.html'), 'utf8');
const rel = JSON.parse(readFileSync(join(good.out, 'release.json'), 'utf8'));

// ---- Worker ------------------------------------------------------------------
for (const path of ['/install', '/izz-immich.sh']) {
  test(`${path} returns the script of the released tag, with its version`, async () => {
    const res = await get(good.out, path);
    assert.equal(res.status, 200);
    assert.equal(await res.text(), good.git('show', 'v9.8.7:izz-immich.sh') + '\n');
    assert.equal(res.headers.get('x-izz-version'), '9.8.7');
    assert.equal(res.headers.get('x-izz-commit'), good.git('rev-parse', 'v9.8.7^{commit}'));
    assert.equal(res.headers.get('x-izz-sha256'), sha(good.script));
    assert.match(res.headers.get('content-type'), /^text\/plain; charset=utf-8$/);
    assert.match(res.headers.get('cache-control'), /no-cache/);
  });
}

test('HEAD answers with the same headers and no body', async () => {
  const res = await get(good.out, '/install', { method: 'HEAD' });
  assert.equal(res.status, 200);
  assert.equal(res.headers.get('x-izz-version'), '9.8.7');
  assert.equal((await res.arrayBuffer()).byteLength, 0);
});

test('a script that differs by one byte is never sent', async () => {
  const dir = join(work, 'tampered'); cpSync(good.out, dir, { recursive: true });
  writeFileSync(join(dir, 'izz-immich.sh'), good.script.replace('ran', 'ran'.toUpperCase()));
  for (const path of ['/install', '/izz-immich.sh']) {
    const res = await get(dir, path); const body = await res.text();
    assert.equal(res.status, 503);
    assert.doesNotMatch(body, /VERSION=/);
    assert.equal(res.headers.get('x-izz-version'), null);
    // Someone may still pipe the answer into a shell: it must do nothing and fail.
    const ran = spawnSync('bash', [], { input: body, encoding: 'utf8' });
    assert.equal(ran.status, 1); assert.equal(ran.stdout + ran.stderr, '');
  }
});

test('missing or damaged release data is refused, not guessed', async () => {
  const dir = join(work, 'norelease'); cpSync(good.out, dir, { recursive: true });
  for (const text of [null, '{', '{"version":"9.8.7"}', JSON.stringify({ ...rel, sha256: 'abc' })]) {
    if (text === null) rmSync(join(dir, 'release.json')); else writeFileSync(join(dir, 'release.json'), text);
    for (const path of ['/install', '/SHA256SUMS']) assert.equal((await get(dir, path)).status, 503, `${path} ${text}`);
  }
});

test('/SHA256SUMS is the file of the tag and must list the served script', async () => {
  const res = await get(good.out, '/SHA256SUMS');
  assert.equal(res.status, 200);
  assert.equal(await res.text(), `${sha(good.script)}  izz-immich.sh\n`);
  assert.equal(res.headers.get('x-izz-version'), '9.8.7');
  const dir = join(work, 'sums'); cpSync(good.out, dir, { recursive: true });
  writeFileSync(join(dir, 'SHA256SUMS'), `${sha('other')}  izz-immich.sh\n`);
  assert.equal((await get(dir, '/SHA256SUMS')).status, 503);
});

test('links from the old page keep working', async () => {
  const loc = async (p) => { const r = await get(good.out, p); return [r.status, r.headers.get('location')]; };
  assert.deepEqual(await loc('/download/iscc.sh'), [301, `${ORIGIN}/izz-immich.sh`]);
  assert.deepEqual(await loc('/download/README.vi.md'), [302, `https://github.com/dhd-voz/izz-immich/blob/${rel.commit}/README.vi.md`]);
  assert.deepEqual(await loc('/download/TECHNICAL-SPECIFICATION.vi.md'), [302, `https://github.com/dhd-voz/izz-immich/blob/${rel.commit}/TECHNICAL-SPECIFICATION.vi.md`]);
  for (const p of ['/download/', '/download/other.sh', '/download/README.vi.md/x', '/nope']) assert.equal((await get(good.out, p)).status, 404, p);
});

test('every kind of answer carries the security headers and no cookie', async () => {
  const cases = [['/', 200], ['/install', 200], ['/SHA256SUMS', 200], ['/style.css', 200], ['/img/ok.webp', 200], ['/en', 200], ['/vi', 200],
    ['/download/iscc.sh', 301], ['/nope', 404], ['/', 405, { method: 'POST' }]];
  for (const [path, status, init] of cases) {
    const res = await get(good.out, path, init); const h = res.headers;
    assert.equal(res.status, status, path);
    const csp = h.get('content-security-policy');
    assert.match(csp, /default-src 'none'/); assert.match(csp, /frame-ancestors 'none'/);
    assert.doesNotMatch(csp, /unsafe|https?:|\*/);
    assert.equal(h.get('x-content-type-options'), 'nosniff');
    assert.match(h.get('strict-transport-security'), /^max-age=31536000/);
    assert.equal(h.get('referrer-policy'), 'no-referrer');
    assert.equal(h.get('set-cookie'), null);
  }
});

test('plain http is sent to https, local preview is not', async () => {
  const res = await get(good.out, '/install', {}, 'http://izz-immich.dhd-690.workers.dev');
  assert.equal(res.status, 301);
  assert.equal(res.headers.get('location'), `${ORIGIN}/install`);
  assert.equal((await get(good.out, '/install', {}, 'http://localhost:8787')).status, 200);
});

test('nothing about a visitor is logged', async (t) => {
  const calls = ['log', 'info', 'warn', 'error', 'debug'].map((m) => t.mock.method(console, m, () => {}));
  for (const p of ['/', '/install', '/nope']) await get(good.out, p, { headers: { 'cf-connecting-ip': '203.0.113.7' } });
  assert.equal(calls.reduce((s, c) => s + c.mock.callCount(), 0), 0);
  const conf = JSON.parse(readFileSync(join(SITE, 'wrangler.jsonc'), 'utf8').replace(/^\s*\/\/.*$/gm, ''));
  assert.equal(conf.observability.enabled, false);
  assert.equal(conf.name, 'izz-immich');
  assert.equal(conf.assets.run_worker_first, true);
  assert.equal(conf.assets.binding, 'ASSETS');
  assert.equal(join(SITE, conf.assets.directory), join(SITE, 'dist'));
  assert.ok(existsSync(join(SITE, conf.main)));
  assert.equal(conf.build.command, 'node build.mjs');   // deploy always goes through the strict build
  assert.equal(conf.account_id, undefined);             // this repository is public
});

// ---- Build -------------------------------------------------------------------
test('pin copies version, commit, date and hash from the tag', () => {
  const j = JSON.parse(readFileSync(join(good.dir, 'site/release.json'), 'utf8'));
  assert.equal(j.version, '9.8.7'); assert.equal(j.tag, 'v9.8.7');
  assert.equal(j.commit, good.git('rev-parse', 'v9.8.7^{commit}'));
  assert.equal(j.sha256, sha(good.script)); assert.match(j.date, /^\d{4}-\d\d-\d\d$/);
});

test('pin refuses a tag that contradicts itself and leaves release.json alone', () => {
  for (const [opt, why] of [[{ tag: null }, /v9\.8\.7/], [{ header: '9.8.6' }, /VERSION/], [{ sums: false }, /SHA256SUMS/]]) {
    const r = repo(opt); const before = readFileSync(join(r.dir, 'site/release.json'), 'utf8');
    assert.throws(() => pin(r.dir, 'v9.8.7'), why);
    assert.equal(readFileSync(join(r.dir, 'site/release.json'), 'utf8'), before);
  }
});

test('the build refuses anything that is not exactly the released tag', () => {
  const refuses = (change, why, opt) => {
    const r = released(opt); change(r);
    assert.throws(() => build({ repoDir: r.dir }), why);
    assert.ok(!existsSync(r.out), 'a refused build must leave nothing to deploy');
  };
  refuses((r) => r.git('tag', '-d', 'v9.8.7'), /v9\.8\.7/);
  refuses((r) => { r.git('commit', '-q', '--allow-empty', '-m', 'later'); r.git('tag', '-f', 'v9.8.7'); }, /v9\.8\.7/);
  refuses((r) => r.edit((j) => { j.sha256 = sha('other'); }), /SHA-256/);
  refuses((r) => r.edit((j) => { j.version = '9.8.8'; j.whats_new.version = '9.8.8'; }), /9\.8\.8/);
  refuses((r) => r.edit((j) => { j.whats_new.version = '9.8.6'; }), /whats_new/);
  refuses((r) => writeFileSync(join(r.dir, 'site/public/index.html'), '<p>{{verison}}</p>'), /verison/);
});

test('pin by commit: checked at that commit, built only once it is on origin/main', () => {
  const r = repo({ tag: null }); const commit = r.git('rev-parse', 'HEAD');
  for (const bad of [commit.slice(0, 7), 'main', 'f'.repeat(40)]) assert.throws(() => pin(r.dir, bad));
  assert.equal(pin(r.dir, commit).version, '9.8.7');
  const j = JSON.parse(readFileSync(join(r.dir, 'site/release.json'), 'utf8'));
  assert.equal(j.tag, null); assert.equal(j.commit, commit); assert.equal(j.sha256, sha(r.script));
  r.edit((x) => { x.whats_new.version = '9.8.7'; });
  assert.throws(() => build({ repoDir: r.dir }), /origin\/main/);
  r.git('update-ref', 'refs/remotes/origin/main', commit);
  build({ repoDir: r.dir });
  // A tag made later must point to the same commit.
  r.git('commit', '-q', '--allow-empty', '-m', 'later'); r.git('tag', 'v9.8.7');
  assert.throws(() => build({ repoDir: r.dir }), /v9\.8\.7/);
  const wrong = repo({ tag: null, sums: false });
  assert.throws(() => pin(wrong.dir, wrong.git('rev-parse', 'HEAD')), /SHA256SUMS/);
});

test('a refused build also removes an older one', () => {
  const r = released(); build({ repoDir: r.dir });
  r.git('tag', '-d', 'v9.8.7');
  assert.throws(() => build({ repoDir: r.dir }));
  assert.ok(!existsSync(r.out));
});

test('preview works before the tag exists and says so on the page', () => {
  const r = released(); r.git('tag', '-d', 'v9.8.7');
  build({ repoDir: r.dir, preview: true });
  const html = readFileSync(join(r.out, 'vi.html'), 'utf8');
  assert.match(html, /class="preview"/); assert.match(html, /chưa được phát hành/); assert.match(html, /noindex/);
  assert.doesNotMatch(page, /class="preview"|noindex/);
});

test('pack makes a folder that deploys without git and carries the right hash', async () => {
  const r = released(); const dir = join(work, 'pack');
  pack(dir, { repoDir: r.dir });
  const conf = readFileSync(join(dir, 'wrangler.jsonc'), 'utf8');
  const j = JSON.parse(conf.replace(/^\s*\/\/.*$/gm, ''));
  assert.equal(j.build, undefined); assert.equal(j.assets.directory, './dist'); assert.equal(j.observability.enabled, false);
  const guide = readFileSync(join(dir, 'HUONG-DAN.md'), 'utf8');
  assert.doesNotMatch(guide, /\{\{/); assert.equal(guide.split(sha(r.script)).length - 1, 2);
  assert.equal((await get(join(dir, 'dist'), '/install')).status, 200);
  for (const [, block] of guide.matchAll(/```bash\n([\s\S]*?)```/g)) assert.equal(spawnSync('bash', ['-n'], { input: block }).status, 0);
  assert.throws(() => pack(dir, { repoDir: r.dir }), /already exists/);
});

test('verify compares site and GitHub with release.json', async (t) => {
  let github = good.script;
  t.mock.method(globalThis, 'fetch', async (url) => (String(url).startsWith('https://raw.')
    ? new Response(github) : get(good.out, new URL(url).pathname)));
  assert.equal((await verify(ORIGIN, { repoDir: good.dir })).ok, true);
  github += '#';
  const r = await verify(ORIGIN, { repoDir: good.dir });
  assert.equal(r.ok, false); assert.deepEqual(r.lines.map((l) => l.slice(0, 4)), ['OK  ', 'OK  ', 'FAIL']);
});

test('no command box holds two lines: sudo would read the second one as the password', () => {
  for (const [, c] of page.matchAll(/<pre><code[^>]*>([^<]*)<\/code>/g)) assert.doesNotMatch(c, /\n/);
});

// ---- Page --------------------------------------------------------------------
test('version, date, hash and commit on the page come from release.json', () => {
  assert.doesNotMatch(page, /\{\{|\}\}/);
  const [y, m, d] = rel.date.split('-');
  for (const s of ['9.8.7', rel.sha256, rel.commit, `${d}/${m}/${y}`]) assert.ok(page.includes(s), s);
  // The template itself must not carry a tool version: release.json is the only place.
  // The one exception is the link to the last v3.
  const template = readFileSync(join(SITE, 'public/index.html'), 'utf8').replaceAll(/tree\/404fd3f\w+">v3\.4\.1</g, '');
  assert.doesNotMatch(template, /3\.\d+\.\d+/);
  assert.doesNotMatch(template, /[0-9a-f]{40}/);
});

test('the backup advice comes before the first command', () => {
  assert.ok(page.indexOf('id="sao-luu"') > 0);
  assert.ok(page.indexOf('id="sao-luu"') < page.indexOf('id="cmd-install"'));
});

test('the page is self-contained and fits the policy', () => {
  for (const [, url] of (page + en).matchAll(/<(?:script|img|link|source)\b[^>]*?(?:src|href)="([^"]+)"/g))
    assert.match(url, new RegExp(`^/|^${ORIGIN}/`), url);
  assert.doesNotMatch(page, /<style|\sstyle=|\son\w+=|<script(?![^>]*\ssrc=)|<iframe|<form/);
  // A picture without its size has no height until it loads, and a clipped one then never loads.
  for (const [img] of page.matchAll(/<img\b[^>]*>/g)) assert.match(img, / width="\d+" height="\d+"/);
  const css = readFileSync(join(SITE, 'public/style.css'), 'utf8');
  assert.doesNotMatch(css, /@import|https?:|\/\/[a-z]/);
  for (const [, url] of (page + css).matchAll(/(?:src|href)="(\/[a-z][^"?#]*)"|url\((\/[^)]+)\)/g).map((m) => [0, m[1] ?? m[2]]))
    if (!['/install', '/izz-immich.sh', '/SHA256SUMS', '/vi', '/en'].includes(url)) assert.ok(existsSync(join(good.out, url)), url);
});

test('every text exists in both languages, and each page holds only its own', () => {
  const template = readFileSync(join(SITE, 'public/index.html'), 'utf8');
  const count = (l) => template.split(`<span lang="${l}">`).length - 1;
  assert.ok(count('vi') > 40); assert.equal(count('vi'), count('en'));
  assert.match(page, /<html lang="vi">/); assert.match(en, /<html lang="en">/);
  const meta = (h, re) => h.match(re)?.[1];
  for (const re of [/<title>([^<]+)/, /name="description" content="([^"]+)/, /og:title" content="([^"]+)/, /og:locale" content="([^"]+)/, /rel="canonical" href="([^"]+)/])
    { assert.ok(meta(page, re)); assert.ok(meta(en, re)); assert.notEqual(meta(page, re), meta(en, re)); }
  const text = en.replace('>Tiếng Việt<', '><').replace(/<[^>]+>/g, ' ');
  assert.doesNotMatch(text, /[à-ỹđ]/i);
  for (const h of [page, en]) assert.doesNotMatch(h, /<!--|<span lang/);
  assert.match(page, /href="\/en"/); assert.match(en, /href="\/vi"/);
});

test('one card for each task, and without scripts nothing is hidden', () => {
  for (const h of [page, en]) {
    const cards = [...h.matchAll(/<a id="chon-([^"]+)" href="#([^"]+)"/g)].map((m) => { assert.equal(m[1], m[2]); return m[2]; });
    assert.deepEqual(cards, ['cai-moi', 'mo-trang', 'cap-nhat', 'truc-trac']);
    assert.deepEqual([...h.matchAll(/<section class="task[^"]*" id="([^"]+)"/g)].map((m) => m[1]), cards);
    assert.equal(h.match(/class="task[^"]* on"/g).length, 1);
  }
  const css = readFileSync(join(SITE, 'public/style.css'), 'utf8');
  assert.match(css, /@media \(scripting:enabled\)\{\.task:not\(\.on\)\{display:none\}\}/);
});

test('/ follows the language of the browser', async () => {
  const lang = async (al) => {
    const res = await get(good.out, '/', al === null ? {} : { headers: { 'accept-language': al } });
    assert.equal(res.headers.get('vary'), 'Accept-Language');
    return (await res.text()).match(/<html lang="(..)"/)[1];
  };
  const cases = [[null, 'vi'], ['*', 'vi'], ['vi-VN,vi;q=0.9,en;q=0.8', 'vi'], ['en-US,en;q=0.9', 'en'], ['en;q=0.5, vi;q=0.9', 'vi'],
    ['en-GB,vi;q=0.3', 'en'], ['de-DE,de;q=0.9', 'en'], ['ja,vi;q=0.5', 'vi'], ['vi;q=0,en', 'en'], [';;q=x', 'vi']];
  for (const [al, want] of cases) assert.equal(await lang(al), want, String(al));
});

test('v4 is called experimental, with the last v3 at a fixed commit', () => {
  assert.match(page, /thử nghiệm/); assert.match(en, /experimental/);
  for (const p of [page, en]) assert.match(p, /tree\/404fd3f575fcba7daf89e8e6de704c76e433f3f9">v3\.4\.1</);
});

test('with a release/ folder the built file is served, never the source in the root', async () => {
  const r = repo({ tag: null }); const built = r.script + '# built\n'; const d = join(r.dir, 'release/v9.8.7');
  mkdirSync(d, { recursive: true });
  writeFileSync(join(d, 'izz-immich.sh'), built); writeFileSync(join(d, 'SHA256SUMS'), `${sha(built)}  izz-immich.sh\n`);
  r.git('add', '-A'); r.git('commit', '-qm', 'built'); r.git('tag', '-a', 'v9.8.7', '-m', 'x');
  pin(r.dir, 'v9.8.7'); r.edit((j) => { j.whats_new.version = j.version; }); build({ repoDir: r.dir });
  assert.equal(await (await get(r.out, '/install')).text(), built);
  assert.ok(readFileSync(join(r.out, 'vi.html'), 'utf8').includes('/release/v9.8.7/SHA256SUMS'));
});

test('the demo comes from the released commit, as files the policy allows', async () => {
  // A release without a mockup for the public: no page and no button.
  assert.equal((await get(good.out, '/demo')).status, 404); assert.doesNotMatch(page + en, /\/demo|dung-thu/);
  const r = repo({ tag: null }); const ui = join(r.dir, 'web/ui');
  for (const [f, text] of Object.entries({ 'js/00-core.js': 'one', 'js/05-demo.js': 'id="demo-get"', 'js/06-live.js': 'SECRET-LIVE', 'css/a.css': 'b{background:url(@@img/p.webp@@)}', 'img/p.webp': 'pic', 'img/other.webp': 'x' }))
    { mkdirSync(dirname(join(ui, f)), { recursive: true }); writeFileSync(join(ui, f), text); }
  r.git('add', '-A'); r.git('commit', '-qm', 'ui'); r.git('tag', '-a', 'v9.8.7', '-m', 'x'); pin(r.dir, 'v9.8.7'); r.edit((j) => { j.whats_new.version = j.version; });
  writeFileSync(join(ui, 'js/00-core.js'), 'unreleased');
  build({ repoDir: r.dir });
  const res = await get(r.out, '/demo'); assert.equal(res.status, 200); assert.match(res.headers.get('content-security-policy'), /script-src 'self'/);
  const html = await res.text(); assert.doesNotMatch(html, /<style|\sstyle=|\son\w+=|<script(?![^>]*\ssrc=)|https?:\/\/(?!izz-immich\.dhd-690)/);
  assert.equal(await (await get(r.out, '/demo/demo.js')).text(), 'one\nid="demo-get"');
  assert.match(await (await get(r.out, '/demo/demo.css')).text(), /@font-face[\s\S]*url\(\/demo\/p\.webp\)/);
  assert.equal(await (await get(r.out, '/demo/p.webp')).text(), 'pic'); assert.equal((await get(r.out, '/demo/other.webp')).status, 404);
  assert.match(readFileSync(join(r.out, 'vi.html'), 'utf8'), /href="\/demo\?lang=vi"/); assert.match(readFileSync(join(r.out, 'en.html'), 'utf8'), /href="\/demo\?lang=en"/);
});

test('copy rules: no long dash, no emoji, unique ids, anchors land', () => {
  const text = (page + en).replace(/<[^>]+>/g, ' ');
  assert.doesNotMatch(text, /[—–]/); assert.doesNotMatch(text, /\p{Extended_Pictographic}/u);
  const ids = [...page.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1]);
  assert.equal(new Set(ids).size, ids.length);
  for (const [, a] of page.matchAll(/href="#([^"]+)"/g)) assert.ok(ids.includes(a), a);
});

test('the commands on the page work, and a changed file is not run', async () => {
  const cmd = (id) => page.match(new RegExp(`<code id="${id}">([^<]+)</code>`))[1].replaceAll('&quot;', '"').replaceAll('&amp;', '&');
  const server = await serve(good.out, 0);
  const home = join(work, 'home'); mkdirSync(join(home, 'bin'), { recursive: true });
  // Stand-in for sudo: runs the rest as the test user.
  writeFileSync(join(home, 'bin/sudo'), '#!/bin/bash\nexec "$@"\n', { mode: 0o755 });
  // The page points at the real host; only the host is swapped for the local server.
  const { spawn } = await import('node:child_process');
  const run = (line) => new Promise((done) => {
    const p = spawn('bash', ['-c', line.replaceAll(ORIGIN, server.url)], { cwd: home, env: { PATH: `${home}/bin:${process.env.PATH}`, LC_ALL: 'C', NO_PROXY: '*', no_proxy: '*' } });
    let out = ''; p.stdout.on('data', (b) => { out += b; }); p.stderr.on('data', (b) => { out += b; });
    p.on('close', (code) => done({ code, out }));
  });
  try {
    // The same line installs and updates.
    assert.equal(cmd('cmd-install'), cmd('cmd-update')); assert.ok(cmd('cmd-install').includes(`${ORIGIN}/izz-immich.sh`));
    const ok = await run(cmd('cmd-install'));
    assert.equal(ok.code, 0, ok.out); assert.match(ok.out, /izz-immich\.sh: OK\nran 9\.8\.7/);
    const bad = await run(cmd('cmd-install').replace(' && echo', ' && echo "echo evil" >> izz-immich.sh && echo'));
    assert.notEqual(bad.code, 0); assert.match(bad.out, /FAILED/); assert.doesNotMatch(bad.out, /ran |^evil/m);
    const gone = await run(cmd('cmd-install').replace('/izz-immich.sh &&', '/nope.sh &&'));
    assert.notEqual(gone.code, 0); assert.match(gone.out, /404/); assert.doesNotMatch(gone.out, /ran /);
  } finally { server.close(); }
});
