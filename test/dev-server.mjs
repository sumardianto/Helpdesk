// Server uji lokal: menyajikan web/ dengan klien Supabase tiruan yang memanggil PostgreSQL lokal.
//   PORT=4100 MOCK_NOW='2026-11-27 10:30+07' node test/dev-server.mjs
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const DB = process.env.DB || 'hdweb';
const NOW = process.env.MOCK_NOW || '';
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml' };

const psql = (sql) => new Promise((resolve) => {
  const p = execFile('su', ['postgres', '-c', `psql -X -At -v ON_ERROR_STOP=1 -d ${DB}`], { maxBuffer: 50e6 }, (err, out, errOut) => resolve({ err: err ? String(errOut) : null, out: String(out).trim() }));
  p.stdin.end((NOW ? `select set_config('app.now', '${NOW}', false) \\g /dev/null\n` : '') + sql);
});
const q = (s) => `'${String(s).replace(/'/g, "''")}'`;
const lit = (v) => v === null || v === undefined ? 'null'
  : typeof v === 'object' ? `${q(JSON.stringify(v))}::jsonb`
  : typeof v === 'number' || typeof v === 'boolean' ? String(v) : q(v);

async function handleRpc(body) {
  if (body.op === 'uid') {
    const name = body.email.split('@')[0].replace(/[._]/g, ' ').replace(/\b\w/g, (c) => c.toUpperCase());
    const r = await psql(`insert into auth.users (email, raw_user_meta_data) select ${q(body.email)}, jsonb_build_object('full_name', ${q(name)})
      where not exists (select 1 from auth.users where email = ${q(body.email)});
      select id from auth.users where email = ${q(body.email)};`);
    return { uid: r.out.split('\n').pop() };
  }
  if (body.op === 'upload') return { ok: true };
  if (!/^[a-z_]+$/.test(body.fn)) return { error: 'fungsi tidak valid' };
  const call = `public.${body.fn}(${Object.entries(body.args || {}).map(([k, v]) => `${k} => ${lit(v)}`).join(', ')})`;
  const r = await psql(`select test.call(${q(body.email || '')}, $q$${call}$q$);`);
  if (r.err) return { error: (r.err.match(/ERROR:\s+(.*)/) || [, r.err])[1].trim() };
  return { data: r.out ? JSON.parse(r.out) : null };
}

http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  try {
    if (req.method === 'POST' && url.pathname === '/mock/rpc') {
      let raw = ''; for await (const c of req) raw += c;
      res.writeHead(200, { 'content-type': 'application/json' });
      return res.end(JSON.stringify(await handleRpc(JSON.parse(raw))));
    }
    if (url.pathname === '/config.js') {
      res.writeHead(200, { 'content-type': TYPES['.js'] });
      return res.end(`window.HELPDESK_CONFIG = { mock: true, appName: 'Helpdesk', helpdeskEmail: 'helpdesk@perusahaan.co.id', loginProviders: ['google','azure'], mockLoginEmail: ${JSON.stringify(process.env.MOCK_LOGIN || 'andi@gmail.com')} };`);
    }
    const file = url.pathname === '/mock-client.js' ? path.join(root, 'test/mock/mock-client.js')
      : path.join(root, 'web', path.normalize(url.pathname === '/' ? 'index.html' : url.pathname).replace(/^(\.\.[/\\])+/, ''));
    if (!fs.existsSync(file)) { res.writeHead(404); return res.end('not found'); }
    res.writeHead(200, { 'content-type': TYPES[path.extname(file)] || 'application/octet-stream' });
    fs.createReadStream(file).pipe(res);
  } catch (e) {
    res.writeHead(500); res.end(String(e));
  }
}).listen(Number(process.env.PORT || 4100), () => console.log(`dev server http://localhost:${process.env.PORT || 4100}`));
