// Uji Edge Function mail-sync: Microsoft Graph ditiru, database = PostgreSQL lokal (lewat psql).
// Jalankan: node --test test/mail-sync.test.mjs   (setelah ./test/run-db-test.sh)
import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';
import os from 'node:os';

const require = createRequire(import.meta.url);
const esbuild = require(process.env.ESBUILD || '/opt/npm-tools/node_modules/esbuild');
const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const DB = process.env.DB || 'hdweb';

// ---- psql helper ----
const psql = (sql) => execFileSync('su', ['postgres', '-c', `psql -X -At -v ON_ERROR_STOP=1 -d ${DB}`], { input: sql }).toString().trim();
const lit = (v) => v === null || v === undefined ? 'null'
  : typeof v === 'object' ? `'${JSON.stringify(v).replace(/'/g, "''")}'::jsonb`
  : typeof v === 'number' || typeof v === 'boolean' ? String(v)
  : `'${String(v).replace(/'/g, "''")}'`;
const fakeDb = {
  rpc: async (fn, args) => {
    const call = `public.${fn}(${Object.entries(args).map(([k, v]) => `${k} => ${lit(v)}`).join(', ')})`;
    try {
      const out = psql(`select test.service($q$${call}$q$);`);
      return { data: out ? JSON.parse(out) : null, error: null };
    } catch (e) {
      return { data: null, error: { message: String(e.stderr || e.message) } };
    }
  },
  storage: { from: () => ({ upload: async (p) => { uploads.push(p); return { error: null }; } }) },
};
const uploads = [];

// ---- tiruan Microsoft Graph ----
const calls = [];
let inbox = [];
globalThis.fetch = async (url, init = {}) => {
  url = String(url);
  calls.push({ url, method: init.method || 'GET', body: init.body });
  const ok = (body, status = 200) => new Response(body === null ? null : JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });
  if (url.includes('/oauth2/v2.0/token')) return ok({ access_token: 'tok', expires_in: 3600 });
  if (url.includes('/mailFolders/inbox/messages')) return ok({ value: inbox.filter((m) => !m.isRead) });
  if (url.includes('/attachments')) return ok({ value: [
    { '@odata.type': '#microsoft.graph.fileAttachment', name: 'foto error.png', contentType: 'image/png', size: 4, isInline: false, contentBytes: btoa('abcd') },
    { '@odata.type': '#microsoft.graph.fileAttachment', name: 'logo.png', contentType: 'image/png', size: 4, isInline: true, contentBytes: btoa('x') },
  ] });
  if (init.method === 'PATCH') { const id = url.split('/messages/')[1]; inbox.find((m) => m.id === id).isRead = true; return ok(null, 200); }
  if (url.endsWith('/sendMail')) {
    const to = JSON.parse(init.body).message.toRecipients[0].emailAddress.address;
    return to === 'gagal@contoh.com' ? ok({ error: { message: 'Recipient rejected' } }, 400) : ok(null, 202);
  }
  return ok({ error: { message: 'tidak ditiru: ' + url } }, 404);
};

// ---- bundel fungsi untuk Node ----
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'mailsync-'));
const stub = path.join(tmp, 'supabase-stub.mjs');
fs.writeFileSync(stub, 'export const createClient = () => { throw new Error("tidak dipakai di uji"); };');
const out = path.join(tmp, 'fn.mjs');
esbuild.buildSync({
  entryPoints: [path.join(root, 'supabase/functions/mail-sync/index.ts')], bundle: true, format: 'esm', platform: 'neutral',
  outfile: out, plugins: [], alias: { 'jsr:@supabase/supabase-js@2': stub }, logLevel: 'silent',
});
const ENV = { CRON_SECRET: 'rahasia', MAIL_PROVIDER: 'graph', MS_TENANT_ID: 't', MS_CLIENT_ID: 'c', MS_CLIENT_SECRET: 's', MS_MAILBOX: 'helpdesk@perusahaan.co.id' };
globalThis.Deno = { env: { get: (k) => ENV[k] } };
const fn = await import(pathToFileURL(out).href);
const run = () => fn.handle(new Request('http://x', { method: 'POST', headers: { 'x-cron-secret': 'rahasia' } }), fakeDb).then((r) => r.json());

test('fungsi murni', () => {
  assert.equal(fn.isAutoMessage('Automatic reply: Cuti'), true);
  assert.equal(fn.isAutoMessage('Laptop rusak', [{ name: 'Auto-Submitted', value: 'auto-replied' }]), true);
  assert.equal(fn.isAutoMessage('Laptop rusak', [{ name: 'Auto-Submitted', value: 'no' }]), false);
  assert.equal(fn.cleanBody('Sudah normal\n\nOn Mon, 10 Nov 2026 Helpdesk wrote:\n> lama'), 'Sudah normal');
  assert.equal(fn.cleanBody('Halo\nDari: Helpdesk\nDikirim: Senin'), 'Halo');
  assert.equal(fn.safeName('foto error (1).png'), 'foto_error_1.png');
});

test('tanpa secret ditolak', async () => {
  const r = await fn.handle(new Request('http://x', { method: 'POST' }), fakeDb);
  assert.equal(r.status, 401);
});

test('email masuk menjadi tiket, lampiran disimpan, balasan otomatis dilewati, antrian terkirim', async () => {
  const before = Number(psql(`select count(*) from public.tickets`));
  inbox = [
    { id: 'A1', subject: 'Monitor berkedip', from: { emailAddress: { address: 'Siti@Gmail.com', name: 'Siti Aminah' } },
      uniqueBody: { content: 'Monitor di meja saya berkedip terus.\n\nOn Mon Helpdesk wrote:\n> lama' }, internetMessageId: '<A1@mail>',
      hasAttachments: true, internetMessageHeaders: [], receivedDateTime: '2026-11-15T07:00:00Z', isRead: false },
    { id: 'A2', subject: 'Automatic reply: cuti', from: { emailAddress: { address: 'cuti@kantor.test' } },
      uniqueBody: { content: 'Saya cuti' }, internetMessageId: '<A2@mail>', hasAttachments: false, receivedDateTime: '2026-11-15T07:01:00Z', isRead: false },
  ];
  psql(`insert into public.email_outbox (to_email, subject, html) values ('gagal@contoh.com', 'uji', '<p>x</p>');`);
  const r = await run();
  assert.equal(r.inbound, 2, JSON.stringify(r));
  assert.ok(r.sent > 0, JSON.stringify(r));
  // Antrian dikirim 25 per menit: jalankan lagi sampai habis
  for (let i = 0; i < 10 && psql(`select count(*) from public.email_outbox where status = 'pending' and attempts = 0`) !== '0'; i++) await run();
  assert.equal(Number(psql(`select count(*) from public.tickets`)), before + 1);
  const t = JSON.parse(psql(`select to_jsonb(t) from public.tickets t order by id desc limit 1`));
  assert.equal(t.channel, 'email');
  assert.equal(t.description, 'Monitor di meja saya berkedip terus.');
  const att = JSON.parse(psql(`select attachments from public.ticket_messages where email_message_id = '<A1@mail>'`));
  assert.equal(att.length, 1, 'lampiran inline dilewati');
  assert.match(att[0].path, /^e\/\d{4}-\d{2}\/.+\/foto_error.png$/);
  assert.equal(uploads.length, 1);
  assert.ok(inbox.every((m) => m.isRead), 'semua ditandai sudah dibaca');
  assert.equal(psql(`select count(*) from public.email_outbox where status = 'pending' and to_email <> 'gagal@contoh.com'`), '0');
  assert.equal(psql(`select status || ':' || last_error from public.email_outbox where to_email = 'gagal@contoh.com'`), 'pending:Graph 400: Recipient rejected');
  const send = calls.find((c) => c.url.endsWith('/sendMail'));
  const body = JSON.parse(send.body);
  assert.equal(body.message.body.contentType, 'HTML');
  assert.ok(calls.some((c) => c.url.includes('/users/helpdesk%40perusahaan.co.id/')), 'memakai kotak helpdesk');
});

test('balasan pelapor lewat email masuk ke tiket yang sama', async () => {
  const code = psql(`select code from public.tickets order by id desc limit 1`);
  inbox.push({ id: 'B1', subject: `RE: [${code}] Monitor berkedip`, from: { emailAddress: { address: 'siti@gmail.com' } },
    uniqueBody: { content: 'Sudah saya coba ganti kabel, masih berkedip' }, internetMessageId: '<B1@mail>', hasAttachments: false,
    receivedDateTime: '2026-11-15T08:00:00Z', isRead: false });
  const r = await run();
  assert.match(r.log.join('\n'), new RegExp(`requester_reply ${code}`));
  assert.equal(psql(`select count(*) from public.ticket_messages m join public.tickets t on t.id = m.ticket_id where t.code = '${code}'`), '2');
});
