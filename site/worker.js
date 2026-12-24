// Release page of izz-immich and the script of exactly one published version.
// Nothing here logs, counts or stores anything about visitors.

const REPO = 'https://github.com/dhd-voz/izz-immich';
const SCRIPT = '/izz-immich.sh';
const SUMS = '/SHA256SUMS';
// Linked from the page that was online before v3.4.1; people still have them in old posts.
const OLD_DOCS = ['README.md', 'README.vi.md', 'CHANGELOG.md', 'TECHNICAL-SPECIFICATION.md', 'TECHNICAL-SPECIFICATION.vi.md'];

const SECURITY = {
  'content-security-policy': "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  'strict-transport-security': 'max-age=31536000; includeSubDomains',
  'x-content-type-options': 'nosniff',
  'x-frame-options': 'DENY',
  'referrer-policy': 'no-referrer',
  'permissions-policy': 'camera=(), geolocation=(), microphone=(), payment=(), usb=()',
  'cross-origin-opener-policy': 'same-origin',
  'cross-origin-resource-policy': 'same-origin',
};

function reply(body, status = 200, headers = {}) {
  return new Response(body, { status, headers: { 'content-type': 'text/plain; charset=utf-8', ...SECURITY, ...headers } });
}
const redirect = (location, status) => reply(null, status, { location });

async function asset(env, path) {
  const res = await env.ASSETS.fetch(new Request('https://assets.local' + path));
  if (res.status !== 200) throw new Error(`${path}: ${res.status}`);
  return res;
}

async function release(env) {
  const r = await (await asset(env, '/release.json')).json();
  if (!/^\d+\.\d+\.\d+$/.test(r.version) || !/^[0-9a-f]{40}$/.test(r.commit) || !/^[0-9a-f]{64}$/.test(r.sha256))
    throw new Error('release.json is incomplete');
  return r;
}

const hex = (buffer) => [...new Uint8Array(buffer)].map((b) => b.toString(16).padStart(2, '0')).join('');

// The file runs as root on other people's machines, so it is hashed again on
// every request: a wrong upload must end in an error, never in a download.
async function download(env, path) {
  try {
    const rel = await release(env);
    const bytes = await (await asset(env, path)).arrayBuffer();
    const right = path === SCRIPT
      ? hex(await crypto.subtle.digest('SHA-256', bytes)) === rel.sha256
      : new TextDecoder().decode(bytes).split('\n').includes(`${rel.sha256}  izz-immich.sh`);
    if (!right) throw new Error(`${path} does not match release.json`);
    return reply(bytes, 200, { 'cache-control': 'no-cache', 'x-izz-version': rel.version, 'x-izz-commit': rel.commit, 'x-izz-sha256': rel.sha256 });
  } catch {
    // Also valid shell that only fails, in case the answer is piped into bash.
    return reply('# izz-immich: tệp trên trang này không khớp bản đã phát hành nên không được gửi đi.\n'
      + '# izz-immich: the file on this site does not match the published release, so it was not sent.\n'
      + `# ${REPO}\nexit 1\n`, 503, { 'cache-control': 'no-store' });
  }
}

// Vietnamese when the browser prefers it or says nothing (link previews), else English.
function language(request) {
  const wanted = (request.headers.get('accept-language') ?? '').split(',').map((part) => {
    const [tag, ...params] = part.trim().toLowerCase().split(';');
    const q = params.map((p) => p.trim()).find((p) => p.startsWith('q='));
    return { lang: tag.split('-')[0], q: q ? Number(q.slice(2)) || 0 : 1 };
  }).filter((l) => l.lang && l.lang !== '*' && l.q > 0).sort((a, b) => b.q - a.q);
  const best = wanted.find((l) => l.lang === 'vi' || l.lang === 'en') ?? wanted[0];
  return !best || best.lang === 'vi' ? 'vi' : 'en';
}

async function answer(request, env) {
  const url = new URL(request.url);
  if (url.protocol === 'http:' && !['localhost', '127.0.0.1'].includes(url.hostname)) {
    url.protocol = 'https:';
    return redirect(url.href, 301);
  }
  if (request.method !== 'GET' && request.method !== 'HEAD') return reply('GET, HEAD\n', 405, { allow: 'GET, HEAD' });

  const path = url.pathname;
  if (path === '/install' || path === SCRIPT) return download(env, SCRIPT);
  if (path === SUMS) return download(env, SUMS);
  // The old page linked its source code to this name by mistake.
  if (path === '/download/iscc.sh') return redirect(url.origin + SCRIPT, 301);
  if (path.startsWith('/download/') && OLD_DOCS.includes(path.slice(10))) {
    const at = await release(env).then((r) => r.commit, () => 'main');
    return redirect(`${REPO}/blob/${at}/${path.slice(10)}`, 302);
  }

  // "/" follows the browser's language; /vi and /en are fixed addresses.
  const res = path === '/' ? await asset(env, `/${language(request)}`) : await env.ASSETS.fetch(request);
  if (res.status === 404) return reply('Không có trang này. / No such page.\n' + url.origin + '/\n', 404);
  const headers = new Headers(res.headers);
  for (const [k, v] of Object.entries(SECURITY)) headers.set(k, v);
  if (path.startsWith('/fonts/')) headers.set('cache-control', 'public, max-age=31536000, immutable');
  if (path === '/') { headers.set('vary', 'Accept-Language'); headers.set('cache-control', 'private, no-cache'); headers.delete('etag'); }
  return new Response(res.body, { status: res.status, headers });
}

export default {
  async fetch(request, env) {
    const res = await answer(request, env);
    return request.method === 'HEAD' ? new Response(null, res) : res;
  },
};
