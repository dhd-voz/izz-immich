// Local preview without Cloudflare: node site/serve.mjs [port]
// Runs the real worker.js over site/dist. Listens on 127.0.0.1 only.
import { createServer } from 'node:http';
import { readFileSync, statSync } from 'node:fs';
import { dirname, extname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import worker from './worker.js';

const TYPES = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.json': 'application/json', '.jpg': 'image/jpeg', '.svg': 'image/svg+xml', '.webp': 'image/webp', '.woff2': 'font/woff2' };

// Stand-in for the ASSETS binding, reduced to what worker.js relies on.
export const assetsFrom = (dir) => ({
  async fetch(request) {
    let path = decodeURIComponent(new URL(request.url).pathname);
    // Cloudflare serves name.html at /name and redirects the long form.
    if (path.endsWith('.html')) return new Response(null, { status: 307, headers: { location: path.slice(0, -5) } });
    if (statSync(join(dir, normalize(path + '.html')), { throwIfNoEntry: false })?.isFile()) path += '.html';
    const file = join(dir, normalize(path));
    if (!statSync(file, { throwIfNoEntry: false })?.isFile()) return new Response(null, { status: 404 });
    return new Response(readFileSync(file), { headers: { 'content-type': TYPES[extname(file)] ?? 'application/octet-stream' } });
  },
});

export function serve(dir, port) {
  const server = createServer(async (req, res) => {
    const r = await worker.fetch(new Request(`http://localhost${req.url}`, { method: req.method, headers: req.headers }), { ASSETS: assetsFrom(dir) });
    res.writeHead(r.status, Object.fromEntries(r.headers));
    res.end(Buffer.from(await r.arrayBuffer()));
  });
  return new Promise((ok, no) => {
    server.on('error', no);
    server.listen(port, '127.0.0.1', () => ok({ url: `http://127.0.0.1:${server.address().port}`, close: () => server.close() }));
  });
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { url } = await serve(join(dirname(fileURLToPath(import.meta.url)), 'dist'), Number(process.argv[2] ?? 8787));
  console.log(url);
}
