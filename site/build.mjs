// Release page tool. Standard library only.
//   node site/build.mjs pin v3.4.1     write release.json from a git tag
//   node site/build.mjs                build site/dist; refuses unless the tag matches release.json
//   node site/build.mjs --preview      same without the tag; the page says it is a preview
//   node site/build.mjs verify <url>   compare a deployed site with release.json and with GitHub
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const SITE_URL = 'https://izz-immich.dhd-690.workers.dev';
const REPO_URL = 'https://github.com/dhd-voz/izz-immich';
const RAW_URL = 'https://raw.githubusercontent.com/dhd-voz/izz-immich';
const IMAGES = ['base', 'disk', 'copy'];
const REPO_DIR = join(dirname(fileURLToPath(import.meta.url)), '..');

const sha256 = (bytes) => createHash('sha256').update(bytes).digest('hex');
const git = (repoDir, ...args) => execFileSync('git', ['-C', repoDir, ...args], { stdio: ['ignore', 'pipe', 'ignore'], maxBuffer: 64 << 20 });
const readRelease = (repoDir) => JSON.parse(readFileSync(join(repoDir, 'site/release.json'), 'utf8'));

function tagCommit(repoDir, tag) {
  try { return git(repoDir, 'rev-parse', '--verify', `refs/tags/${tag}^{commit}`).toString().trim(); } catch { return null; }
}

// Everything the site serves is read from the commit, never from the working
// tree, which may hold unreleased changes.
function filesAt(repoDir, commit, version) {
  const show = (f) => {
    try { return git(repoDir, 'show', `${commit}:${f}`); } catch { throw new Error(`${f} not found in commit ${commit}`); }
  };
  const script = show('izz-immich.sh'); const sums = show('SHA256SUMS'); const hash = sha256(script);
  const inside = script.toString().match(/^VERSION="([^"]*)"$/m)?.[1];
  if (inside !== version) throw new Error(`izz-immich.sh in ${commit} says VERSION="${inside}", expected ${version}`);
  if (!sums.toString().split('\n').includes(`${hash}  izz-immich.sh`))
    throw new Error(`SHA256SUMS in ${commit} does not list izz-immich.sh with ${hash}`);
  return { script, sums, hash };
}

export function pin(repoDir, tag) {
  if (!/^v\d+\.\d+\.\d+$/.test(tag ?? '')) throw new Error('usage: node site/build.mjs pin vX.Y.Z');
  const commit = tagCommit(repoDir, tag);
  if (!commit) throw new Error(`git tag ${tag} does not exist here`);
  const version = tag.slice(1);
  const { hash } = filesAt(repoDir, commit, version);
  const date = git(repoDir, 'for-each-ref', '--format=%(creatordate:short)', `refs/tags/${tag}`).toString().trim();
  const next = { ...readRelease(repoDir), version, tag, date, commit, sha256: hash };
  writeFileSync(join(repoDir, 'site/release.json'), JSON.stringify(next, null, 2) + '\n');
  return next;
}

function check(repoDir, rel, preview) {
  if (rel.tag !== `v${rel.version}`) throw new Error(`release.json: tag ${rel.tag} is not v${rel.version}`);
  if (!/^\d{4}-\d\d-\d\d$/.test(rel.date)) throw new Error('release.json: date must be YYYY-MM-DD');
  if (rel.whats_new?.version !== rel.version) throw new Error(`release.json: whats_new is about ${rel.whats_new?.version}, not ${rel.version}`);
  if (!preview) {
    const commit = tagCommit(repoDir, rel.tag);
    if (commit !== rel.commit) throw new Error(`git tag ${rel.tag} points to ${commit ?? 'nothing'}, release.json says ${rel.commit}. Run: node site/build.mjs pin ${rel.tag}`);
  }
  const files = filesAt(repoDir, rel.commit, rel.version);
  if (files.hash !== rel.sha256) throw new Error(`SHA-256 of izz-immich.sh is ${files.hash}, release.json says ${rel.sha256}`);
  return files;
}

const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const both = (t) => `<span lang="vi">${esc(t.vi)}</span><span lang="en">${esc(t.en)}</span>`;

function render(template, rel, preview) {
  const [y, m, d] = rel.date.split('-');
  const values = {
    version: rel.version, tag: rel.tag, commit: rel.commit, commit_short: rel.commit.slice(0, 7), sha256: rel.sha256,
    date: rel.date, date_vi: `${d}/${m}/${y}`,
    date_en: new Intl.DateTimeFormat('en-GB', { dateStyle: 'long', timeZone: 'UTC' }).format(new Date(rel.date)),
    site: SITE_URL, repo: REPO_URL,
    robots: preview ? '<meta name="robots" content="noindex">' : '',
    preview: preview ? `<p class="preview">${both({ vi: `Bản xem trước. Phiên bản ${rel.version} chưa được phát hành.`, en: `Preview. Version ${rel.version} has not been released.` })}</p>` : '',
    whats_new: rel.whats_new.groups.map((g) => `<div class="news"><h3>${both(g.title)}</h3><ul>${g.items.map((i) => `<li>${both(i)}</li>`).join('')}</ul></div>`).join('\n'),
  };
  return template.replace(/\{\{(\w+)\}\}/g, (_, key) => {
    if (!Object.hasOwn(values, key)) throw new Error(`index.html: unknown placeholder ${key}`);
    return values[key];
  });
}

export function build({ repoDir = REPO_DIR, imgDir = join(repoDir, 'web/ui/img'), preview = false } = {}) {
  const out = join(repoDir, 'site/dist'); const tmp = `${out}.tmp`;
  // Removed first: after a refusal there must be nothing old left to deploy.
  for (const d of [out, tmp]) rmSync(d, { recursive: true, force: true });
  const rel = readRelease(repoDir);
  const files = check(repoDir, rel, preview);
  const html = render(readFileSync(join(repoDir, 'site/public/index.html'), 'utf8'), rel, preview);
  for (const i of IMAGES) if (!existsSync(join(imgDir, `${i}.webp`))) throw new Error(`missing picture ${join(imgDir, `${i}.webp`)}`);
  cpSync(join(repoDir, 'site/public'), tmp, { recursive: true });
  mkdirSync(join(tmp, 'img'), { recursive: true });
  for (const i of IMAGES) cpSync(join(imgDir, `${i}.webp`), join(tmp, `img/${i}.webp`));
  writeFileSync(join(tmp, 'index.html'), html);
  writeFileSync(join(tmp, 'izz-immich.sh'), files.script);
  writeFileSync(join(tmp, 'SHA256SUMS'), files.sums);
  writeFileSync(join(tmp, 'release.json'), JSON.stringify(rel, null, 2) + '\n');
  renameSync(tmp, out);
  return rel;
}

// Independent check after a deployment: downloads what a visitor would get.
export async function verify(base, { repoDir = REPO_DIR, raw = RAW_URL } = {}) {
  const rel = readRelease(repoDir); const lines = []; let ok = true;
  for (const url of [`${base}/install`, `${base}/izz-immich.sh`, `${raw}/${rel.tag}/izz-immich.sh`]) {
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
    if (cmd === 'pin') { const r = pin(REPO_DIR, arg); console.log(`release.json: ${r.tag} ${r.commit} ${r.sha256}\nNow update whats_new, then run: node site/build.mjs`); }
    else if (cmd === 'verify' && arg) { const r = await verify(arg.replace(/\/$/, '')); console.log(r.lines.join('\n')); if (!r.ok) process.exitCode = 1; }
    else if (cmd === undefined || cmd === '--preview') {
      const r = build({ preview: cmd === '--preview', ...(process.env.IZZ_IMG_DIR && { imgDir: process.env.IZZ_IMG_DIR }) });
      console.log(`site/dist ready: ${r.tag}${cmd ? ' (PREVIEW, do not deploy)' : ''}`);
    } else throw new Error('usage: node site/build.mjs [pin vX.Y.Z | --preview | verify <url>]');
  } catch (e) { console.error(`FAIL ${e.message}`); process.exitCode = 1; }
}
