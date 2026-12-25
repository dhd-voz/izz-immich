// Release page tool. Standard library only.
//   node site/build.mjs pin v3.4.1     write release.json from a git tag, or from a full commit id
//   node site/build.mjs                build site/dist; refuses unless the release is public and matches release.json
//   node site/build.mjs --preview      same for an unpublished commit; the page says it is a preview
//   node site/build.mjs pack <folder>  strict build, then a folder that can be deployed without git
//   node site/build.mjs verify <url>   compare a deployed site with release.json and with GitHub
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const SITE_URL = 'https://izz-immich.dhd-690.workers.dev';
const REPO_URL = 'https://github.com/dhd-voz/izz-immich';
const RAW_URL = 'https://raw.githubusercontent.com/dhd-voz/izz-immich';
const REPO_DIR = join(dirname(fileURLToPath(import.meta.url)), '..');

const sha256 = (bytes) => createHash('sha256').update(bytes).digest('hex');
const git = (repoDir, ...args) => execFileSync('git', ['-C', repoDir, ...args], { stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 64 << 20 });
const readRelease = (repoDir) => JSON.parse(readFileSync(join(repoDir, 'site/release.json'), 'utf8'));

function tagCommit(repoDir, tag) {
  try { return git(repoDir, 'rev-parse', '--verify', `refs/tags/${tag}^{commit}`).toString().trim(); } catch { return null; }
}

// From v4 on the root file is source code; what people run is the built file in release/.
function folderAt(repoDir, commit, version) {
  const dir = `release/v${version}/`;
  try { git(repoDir, 'cat-file', '-e', `${commit}:${dir}izz-immich.sh`); return dir; } catch { return ''; }
}

function versionAt(repoDir, commit) {
  let script;
  try { script = git(repoDir, 'show', `${commit}:izz-immich.sh`).toString(); } catch { throw new Error(`izz-immich.sh not found in commit ${commit}`); }
  const version = script.match(/^VERSION="(\d+\.\d+\.\d+)"$/m)?.[1];
  if (!version) throw new Error(`izz-immich.sh in ${commit} has no VERSION="X.Y.Z"`);
  return version;
}

// Everything the site serves is read from the commit, never from the working
// tree, which may hold unreleased changes.
function filesAt(repoDir, commit, version) {
  const show = (f) => {
    try { return git(repoDir, 'show', `${commit}:${f}`); } catch { throw new Error(`${f} not found in commit ${commit}`); }
  };
  const dir = folderAt(repoDir, commit, version);
  const script = show(`${dir}izz-immich.sh`); const sums = show(`${dir}SHA256SUMS`); const hash = sha256(script);
  const inside = script.toString().match(/^VERSION="([^"]*)"$/m)?.[1];
  if (inside !== version) throw new Error(`izz-immich.sh in ${commit} says VERSION="${inside}", expected ${version}`);
  if (!sums.toString().split('\n').includes(`${hash}  izz-immich.sh`))
    throw new Error(`SHA256SUMS in ${commit} does not list izz-immich.sh with ${hash}`);
  return { script, sums, hash, dir };
}

// The mockup of the control panel, put together from the released commit like web/ui/build_ui.py does, but as separate
// files: the policy of the site allows no inline code. null when that commit has none.
function demoAt(repoDir, commit, version) {
  const list = (dir) => { try { return git(repoDir, 'ls-tree', '--name-only', commit, `web/ui/${dir}/`).toString().split('\n').filter(Boolean).sort(); } catch { return []; } };
  const show = (f) => git(repoDir, 'show', `${commit}:${f}`);
  const js = list('js').filter((f) => f.endsWith('.js') && !f.endsWith('/06-live.js')); const css = list('css').filter((f) => f.endsWith('.css'));
  // Older releases have a mockup that was never meant for the public.
  if (!css.length || !js.some((f) => f.endsWith('/05-demo.js')) || !show('web/ui/js/05-demo.js').includes('id="demo-get"')) return null;
  const pictures = new Set();
  const text = (names) => names.map((f) => show(f).toString()).join('\n').replace(/@@img\/([\w.-]+)@@/g, (_, f) => { pictures.add(f); return `/demo/${f}`; });
  const faces = readFileSync(join(repoDir, 'site/public/style.css'), 'utf8').match(/@font-face\{[^}]*\}/g).join('\n');
  const files = { 'demo.css': `${faces}\n${text(css)}`, 'demo.js': text(js) };
  for (const f of pictures) files[f] = show(`web/ui/img/${f}`);
  const about = 'Bản mẫu trang điều khiển izz-immich với số liệu giả. / A mockup of the izz-immich control panel with sample data.';
  const page = `<!doctype html>
<html lang="vi"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="color-scheme" content="dark"><meta name="theme-color" content="#0d0e10"><title>izz-immich ${version}</title><meta name="description" content="${about}">
<link rel="icon" href="/favicon.png" type="image/png"><link rel="canonical" href="${SITE_URL}/demo">
<link rel="stylesheet" href="/demo/demo.css"><script src="/demo/demo.js" defer></script></head>
<body><noscript>Trang này cần JavaScript. / This page needs JavaScript.</noscript></body></html>
`;
  return { page, files };
}

// Without a tag, being part of GitHub's main branch is what makes a commit public.
const onMain = (repoDir, commit) => {
  try { git(repoDir, 'merge-base', '--is-ancestor', commit, 'refs/remotes/origin/main'); return true; } catch { return false; }
};

export function pin(repoDir, ref) {
  const isTag = /^v\d+\.\d+\.\d+$/.test(ref ?? '');
  // Full ids only: a short one can become ambiguous, a branch name moves.
  if (!isTag && !/^[0-9a-f]{40}$/.test(ref ?? '')) throw new Error('usage: node site/build.mjs pin <vX.Y.Z or full 40-character commit>');
  const commit = isTag ? tagCommit(repoDir, ref) : ref;
  if (!commit) throw new Error(`git tag ${ref} does not exist here`);
  const version = isTag ? ref.slice(1) : versionAt(repoDir, commit);
  const { hash } = filesAt(repoDir, commit, version);
  const date = (isTag ? git(repoDir, 'for-each-ref', '--format=%(creatordate:short)', `refs/tags/${ref}`)
    : git(repoDir, 'show', '-s', '--format=%cs', commit)).toString().trim();
  const next = { ...readRelease(repoDir), version, tag: isTag ? ref : null, date, commit, sha256: hash };
  writeFileSync(join(repoDir, 'site/release.json'), JSON.stringify(next, null, 2) + '\n');
  return next;
}

function check(repoDir, rel, preview) {
  if (!/^\d+\.\d+\.\d+$/.test(rel.version)) throw new Error('release.json: version must be X.Y.Z');
  if (rel.tag !== null && rel.tag !== `v${rel.version}`) throw new Error(`release.json: tag ${rel.tag} is not v${rel.version}`);
  if (!/^\d{4}-\d\d-\d\d$/.test(rel.date)) throw new Error('release.json: date must be YYYY-MM-DD');
  if (rel.whats_new?.version !== rel.version) throw new Error(`release.json: whats_new is about ${rel.whats_new?.version}, not ${rel.version}`);
  if (!preview) {
    // A tag that exists must agree even when the release was pinned by commit.
    const tagged = tagCommit(repoDir, `v${rel.version}`);
    if ((rel.tag || tagged) && tagged !== rel.commit) throw new Error(`git tag v${rel.version} points to ${tagged ?? 'nothing'}, release.json says ${rel.commit}`);
    if (!rel.tag && !tagged && !onMain(repoDir, rel.commit)) throw new Error(`commit ${rel.commit} is not on origin/main, so it is not public`);
  }
  const files = filesAt(repoDir, rel.commit, rel.version);
  if (files.hash !== rel.sha256) throw new Error(`SHA-256 of izz-immich.sh is ${files.hash}, release.json says ${rel.sha256}`);
  return files;
}

const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const both = (t) => `<span lang="vi">${esc(t.vi)}</span><span lang="en">${esc(t.en)}</span>`;

// The template holds both languages; a page keeps one. Blocks: <!--vi-->..<!--en-->..<!--/-->
const only = (html, lang) => html
  .replace(/<!--vi-->([\s\S]*?)<!--en-->([\s\S]*?)<!--\/-->/g, (_, vi, en) => (lang === 'vi' ? vi : en))
  .replace(/<span lang="(vi|en)">([\s\S]*?)<\/span>/g, (_, l, text) => (l === lang ? text : ''));

function render(template, rel, preview, folder, demo) {
  template = template.replace(/<!--demo-->([\s\S]*?)<!--\/demo-->\n?/g, (_, part) => (demo ? part : ''));
  const [y, m, d] = rel.date.split('-');
  const values = {
    version: rel.version, commit: rel.commit, commit_short: rel.commit.slice(0, 7), sha256: rel.sha256,
    date: rel.date, date_vi: `${d}/${m}/${y}`,
    date_en: new Intl.DateTimeFormat('en-US', { dateStyle: 'long', timeZone: 'UTC' }).format(new Date(rel.date)),
    site: SITE_URL, repo: REPO_URL, folder,
    robots: preview ? '<meta name="robots" content="noindex">' : '',
    preview: preview ? `<p class="preview">${both({ vi: `Bản xem trước. Phiên bản ${rel.version} chưa được phát hành.`, en: `Preview. Version ${rel.version} has not been released.` })}</p>` : '',
    news: both(rel.whats_new.text),
  };
  return template.replace(/\{\{(\w+)\}\}/g, (_, key) => {
    if (!Object.hasOwn(values, key)) throw new Error(`index.html: unknown placeholder ${key}`);
    return values[key];
  });
}

export function build({ repoDir = REPO_DIR, preview = false } = {}) {
  const out = join(repoDir, 'site/dist'); const tmp = `${out}.tmp`;
  // Removed first: after a refusal there must be nothing old left to deploy.
  for (const d of [out, tmp]) rmSync(d, { recursive: true, force: true });
  const rel = readRelease(repoDir);
  const files = check(repoDir, rel, preview);
  const demo = demoAt(repoDir, rel.commit, rel.version);
  const html = render(readFileSync(join(repoDir, 'site/public/index.html'), 'utf8'), rel, preview, files.dir, !!demo);
  cpSync(join(repoDir, 'site/public'), tmp, { recursive: true });
  rmSync(join(tmp, 'index.html'));
  for (const lang of ['vi', 'en']) writeFileSync(join(tmp, `${lang}.html`), only(html, lang));
  if (demo) {
    writeFileSync(join(tmp, 'demo.html'), demo.page);
    mkdirSync(join(tmp, 'demo'));
    for (const [name, data] of Object.entries(demo.files)) writeFileSync(join(tmp, 'demo', name), data);
  }
  writeFileSync(join(tmp, 'izz-immich.sh'), files.script);
  writeFileSync(join(tmp, 'SHA256SUMS'), files.sums);
  writeFileSync(join(tmp, 'release.json'), JSON.stringify(rel, null, 2) + '\n');
  renameSync(tmp, out);
  return rel;
}

// For someone who only has Node: the checks already ran here, so the config in
// the folder has no build step. The guide gets the hash of this release.
export function pack(target, { repoDir = REPO_DIR } = {}) {
  if (existsSync(target)) throw new Error(`${target} already exists`);
  const rel = build({ repoDir }); const site = join(repoDir, 'site');
  mkdirSync(target, { recursive: true });
  cpSync(join(site, 'dist'), join(target, 'dist'), { recursive: true });
  cpSync(join(site, 'worker.js'), join(target, 'worker.js'));
  const conf = readFileSync(join(site, 'wrangler.jsonc'), 'utf8');
  const plain = conf.replace(/^.*strict build.*\n.*"build":.*\n/m, '').replace('README.md', 'HUONG-DAN.md');
  if (plain.includes('"build"')) throw new Error('wrangler.jsonc: could not remove the build step');
  writeFileSync(join(target, 'wrangler.jsonc'), plain);
  writeFileSync(join(target, 'HUONG-DAN.md'), readFileSync(join(site, 'HUONG-DAN.md'), 'utf8').replaceAll('{{version}}', rel.version).replaceAll('{{sha256}}', rel.sha256));
  return rel;
}

// Independent check after a deployment: downloads what a visitor would get.
export async function verify(base, { repoDir = REPO_DIR, raw = RAW_URL } = {}) {
  const rel = readRelease(repoDir); const lines = []; let ok = true;
  for (const url of [`${base}/install`, `${base}/izz-immich.sh`, `${raw}/${rel.commit}/${folderAt(repoDir, rel.commit, rel.version)}izz-immich.sh`]) {
    let found;
    try {
      const res = await fetch(url, { cache: 'no-store' });
      found = res.ok ? sha256(new Uint8Array(await res.arrayBuffer())) : `HTTP ${res.status}`;
    } catch (e) { found = `no answer (${e.cause?.code ?? e.message})`; }
    if (found !== rel.sha256) ok = false;
    lines.push(`${found === rel.sha256 ? 'OK  ' : 'FAIL'} ${url} ${found}`);
  }
  return { ok, lines };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [cmd, arg] = process.argv.slice(2);
  try {
    if (cmd === 'pin') { const r = pin(REPO_DIR, arg); console.log(`release.json: ${r.version} ${r.commit} ${r.sha256}\nNow update whats_new, then run: node site/build.mjs`); }
    else if (cmd === 'pack' && arg) { const r = pack(arg); console.log(`${arg} ready: v${r.version}`); }
    else if (cmd === 'verify' && arg) { const r = await verify(arg.replace(/\/$/, '')); console.log(r.lines.join('\n')); if (!r.ok) process.exitCode = 1; }
    else if (cmd === undefined || cmd === '--preview') {
      const r = build({ preview: cmd === '--preview' });
      console.log(`site/dist ready: v${r.version}${cmd ? ' (PREVIEW, do not deploy)' : ''}`);
    } else throw new Error('usage: node site/build.mjs [pin <vX.Y.Z or commit> | --preview | verify <url>]');
  } catch (e) { console.error(`FAIL ${e.message}`); process.exitCode = 1; }
}
