// Uji tampilan web lewat browser (Playwright) memakai server tiruan + data contoh.
//   ./test/reset-db.sh && psql ... < test/demo-seed.sql && node test/e2e.mjs [folder-screenshot]
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import assert from 'node:assert/strict';

const require = createRequire(import.meta.url);
const { chromium } = require(process.env.PLAYWRIGHT || '/opt/npm-tools/node_modules/playwright');
const root = path.dirname(path.dirname(fileURLToPath(import.meta.url)));
const shots = process.argv[2];
const PORT = 4100;
const server = spawn('node', [path.join(root, 'test/dev-server.mjs')], { env: { ...process.env, PORT: String(PORT), MOCK_NOW: '2026-11-27 10:30+07' }, stdio: 'inherit' });
await new Promise((r) => setTimeout(r, 800));
const BASE = `http://localhost:${PORT}/`;
const browser = await chromium.launch();
const errors = [];
let step = '';

async function as(email, opts = {}) {
  const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 }, ...opts });
  await ctx.addInitScript((e) => localStorage.setItem('mock_email', e), email);
  const page = await ctx.newPage();
  page.on('pageerror', (e) => errors.push(`${step}: ${e.message}`));
  page.on('console', (m) => m.type() === 'error' && !/fonts\.g|ERR_|Failed to load resource/.test(m.text()) && errors.push(`${step}: ${m.text()}`));
  return page;
}
const shot = (page, name, full = false) => shots && page.screenshot({ path: path.join(shots, name + '.png'), fullPage: full });

try {
  // 1. Login page
  step = 'login';
  let page = await (await browser.newContext()).newPage();
  await page.goto(BASE);
  await page.waitForSelector('.oauth');
  assert.equal(await page.locator('.oauth').count(), 2);

  // 2. Pelapor membuat tiket dengan saran FAQ
  step = 'pelapor';
  page = await as('andi.saputra@gmail.com');
  await page.goto(BASE);
  await page.waitForSelector('#newForm');
  await page.selectOption('#nfCat', { label: 'Jaringan & Internet' });
  await page.fill('#nfDesc', 'WiFi kantor di lantai 3 tidak bisa konek sejak pagi');
  await page.waitForSelector('.suggest', { timeout: 4000 });
  assert.match(await page.textContent('.suggest'), /WiFi kantor tidak bisa tersambung/);
  await page.click('#nfSubmit');
  await page.waitForSelector('.page-head h1');
  const code = (await page.textContent('.page-head .code')).trim();
  assert.match(code, /^TKT-2611-\d{5}$/);
  assert.match(await page.textContent('.facts'), /Dewi Lestari|Fajar Nugroho/);
  await page.fill('#replyTxt', 'Tambahan: yang kena satu lantai.');
  await page.click('#sendBtn');
  await page.waitForFunction(() => document.querySelectorAll('.m').length === 2);
  const ticketUrl = page.url();
  const ticketId = ticketUrl.split('/').pop();

  // 3. Petugas: dashboard, kanban, balas & selesaikan
  step = 'petugas';
  const assignee = (await page.textContent('.facts')).includes('Dewi') ? 'dewi.lestari@gmail.com' : 'fajar.nugroho@outlook.com';
  page = await as(assignee);
  await page.goto(BASE);
  await page.waitForSelector('.kpis');
  await shot(page, '1-dashboard', true);
  await page.goto(BASE + '#/kanban');
  await page.waitForSelector('.board .card');
  await page.click(`.card:has-text("${code}") [data-move]`);
  await page.selectOption('#dlg-status', 'in_progress');
  await page.click('.modal button.pri');
  await page.waitForSelector(`[data-col="in_progress"] .card:has-text("${code}")`);
  await shot(page, '2-kanban');
  await page.goto(BASE + '#/tiket/' + ticketId);
  await page.waitForSelector('#replyTxt');
  await page.selectOption('#cannedSel', { label: 'Sedang dicek' });
  assert.match(await page.inputValue('#replyTxt'), /sedang kami cek/);
  await page.click('#sendBtn');
  await page.waitForFunction(() => document.querySelectorAll('.m.agent').length === 1);
  await page.fill('#replyTxt', 'switch lantai 3 perlu diganti');
  await page.check('#internalChk');
  await page.click('#sendBtn');
  await page.waitForSelector('.m.internal');
  await page.click('#resolveBtn');
  await page.fill('#dlg-note', 'Switch sudah diganti, koneksi normal kembali.');
  await page.click('.modal button.pri');
  await page.waitForSelector('.page-head .pill.s-resolved');
  await shot(page, '3-tiket-petugas', true);
  // Petugas biasa tidak bisa mengalihkan
  assert.equal(await page.isDisabled('#dAsg'), true);

  // 4. Pelapor konfirmasi & menilai
  step = 'konfirmasi';
  page = await as('andi.saputra@gmail.com', { viewport: { width: 390, height: 844 }, colorScheme: 'dark', deviceScaleFactor: 2 });
  await page.goto(ticketUrl);
  await page.waitForSelector('#okBtn');
  assert.equal(await page.locator('.m.internal').count(), 0, 'catatan internal tersembunyi');
  await page.click('#okBtn');
  await page.waitForSelector('[data-star]');
  await page.click('[data-star="5"]');
  await page.fill('#csatTxt', 'Cepat sekali');
  await page.click('#csatBtn');
  await page.waitForSelector('text=Penilaian Anda');
  await page.goto(BASE);
  await page.waitForSelector('#newForm');
  await shot(page, '4-portal-ponsel', true);
  const sw = await page.evaluate(() => document.documentElement.scrollWidth);
  assert.ok(sw <= 390, 'tidak ada scroll horizontal di ponsel: ' + sw);

  // 5. Supervisor: eskalasi & pengalihan
  step = 'supervisor';
  page = await as('budi.santoso@gmail.com');
  await page.goto(BASE + '#/eskalasi');
  await page.waitForSelector('.esc-card');
  const before = await page.locator('[data-ack]').count();
  await page.locator('[data-ack]').first().click();
  await page.waitForFunction((n) => document.querySelectorAll('[data-ack]').length === n - 1, before);
  await shot(page, '5-eskalasi');
  await page.goto(BASE + '#/tiket');
  await page.waitForSelector('tr.click');
  await page.click('[data-filter="escalated"]');
  await page.waitForSelector('tr.sev-2, tr.sev-1');
  await page.locator('tr.click').first().click();
  await page.waitForSelector('#dAsg:not([disabled])');
  const opts = await page.$$eval('#dAsg option', (o) => o.map((x) => x.value).filter(Boolean));
  const current = await page.inputValue('#dAsg');
  await page.selectOption('#dAsg', opts.find((v) => v !== current));
  await page.waitForSelector('text=Petugas diperbarui');

  // 6. Admin: pengguna & pengaturan
  step = 'admin';
  page = await as('admin@perusahaan.co.id');
  await page.goto(BASE + '#/pengguna');
  await page.waitForSelector('#addUser');
  await page.click('#addUser');
  await page.fill('#dlg-name', 'Wawan Setiawan');
  await page.fill('#dlg-email', 'wawan.setiawan@gmail.com');
  await page.selectOption('#dlg-role', 'agent');
  await page.selectOption('#dlg-department_id', { label: 'IT Support' });
  await page.click('.modal button.pri');
  await page.waitForSelector('text=Wawan Setiawan');
  await page.goto(BASE + '#/pengaturan');
  await page.waitForSelector('#appForm');
  await page.click('#runJobs');
  await page.waitForSelector('text=Selesai:');
  await shot(page, '6-pengaturan', true);
  await page.goto(BASE + '#/lapor');
  await page.fill('#srName', 'Pak Joko (satpam)');
  await page.fill('#srPhone', '0812 3456 7890');
  await page.fill('#srDesc', 'CCTV pos depan mati sejak semalam');
  await page.click('#srForm button.pri');
  await page.waitForSelector('text=via telepon');

  console.log(errors.length ? 'GALAT KONSOL:\n' + errors.join('\n') : 'UJI BROWSER LULUS');
} catch (e) {
  console.error(`GAGAL pada langkah "${step}":`, e.message);
  if (errors.length) console.error(errors.join('\n'));
  process.exitCode = 1;
} finally {
  await browser.close();
  server.kill();
}
